// CsvQuery.macos — ColumnAnalyzer.cpp: column type detection.
// Faithful port of Csv/CsvColumnAnalyzer.cs (the COMMONONLY build, which is
// what the Windows plugin ships) and Csv/CsvColumnTypes.cs.

#include "CsvEngine.h"

#include <algorithm>
#include <cctype>

namespace cq {

static bool isWsA(char c) {
    unsigned char u = (unsigned char)c;
    return u < 0x80 && isspace(u);
}

static bool isNullOrWhiteSpace(const std::string &s) {
    for (char c : s)
        if (!isWsA(c)) return false;
    return true;
}

// ── decimal parsing (C# decimal.TryParse with NumberStyles.Number) ─────────
//
// NumberStyles.Number = leading/trailing whitespace, leading OR trailing
// sign, group separators between integer digits, one decimal point. No
// exponent. The Local variant additionally allows a currency symbol
// (NumberStyles.AllowCurrencySymbol). decimal overflows past ~29 significant
// digits, which TryParse reports as failure.

namespace {
struct NumFormat {
    std::string decimalSep;
    std::string groupSep;
    std::string currency;  // empty = not allowed
};
}  // namespace

static bool matchAt(const std::string &s, size_t i, const std::string &tok) {
    return !tok.empty() && s.compare(i, tok.size(), tok) == 0;
}

static bool tryParseDecimal(const std::string &s, const NumFormat &fmt) {
    size_t i = 0;
    const size_t n = s.size();
    bool sign = false, currency = false;
    int digits = 0;

    while (i < n && isWsA(s[i])) i++;
    // leading sign / currency in either order
    for (int k = 0; k < 2; k++) {
        if (!sign && i < n && (s[i] == '+' || s[i] == '-')) {
            sign = true;
            i++;
        } else if (!currency && matchAt(s, i, fmt.currency)) {
            currency = true;
            i += fmt.currency.size();
        }
    }
    // integer digits with group separators
    bool prevDigit = false;
    while (i < n) {
        if (isdigit((unsigned char)s[i])) {
            digits++;
            prevDigit = true;
            i++;
        } else if (prevDigit && matchAt(s, i, fmt.groupSep)) {
            // group separator must be followed by another digit eventually;
            // C# is lenient — accept and keep going
            size_t j = i + fmt.groupSep.size();
            if (j < n && isdigit((unsigned char)s[j])) {
                i = j;
                prevDigit = false;
            } else
                break;
        } else
            break;
    }
    // decimal part
    if (i < n && matchAt(s, i, fmt.decimalSep)) {
        i += fmt.decimalSep.size();
        while (i < n && isdigit((unsigned char)s[i])) {
            digits++;
            i++;
        }
    }
    // trailing sign / currency in either order
    for (int k = 0; k < 2; k++) {
        if (!sign && i < n && (s[i] == '+' || s[i] == '-')) {
            sign = true;
            i++;
        } else if (!currency && matchAt(s, i, fmt.currency)) {
            currency = true;
            i += fmt.currency.size();
        }
    }
    while (i < n && isWsA(s[i])) i++;

    return i == n && digits > 0 && digits <= 29;
}

bool ColumnAnalyzer::isDecimal(const std::string &text, unsigned char allowedTypes) {
    // Try invariant, comma and user local settings (same order as Windows).
    if (allowedTypes & DecInvariant) {
        static const NumFormat dotDecimal{".", " ", ""};
        if (tryParseDecimal(text, dotDecimal)) {
            decimalType = DecInvariant;
            return true;
        }
    }
    if (allowedTypes & DecComma) {
        static const NumFormat commaDecimal{",", " ", ""};
        if (tryParseDecimal(text, commaDecimal)) {
            decimalType = DecComma;
            return true;
        }
    }
    if (allowedTypes & DecLocal) {
        const EngineConfig &cfg = engineConfig();
        NumFormat local{cfg.localeDecimalSep, cfg.localeGroupSep, cfg.localeCurrencySymbol};
        if (tryParseDecimal(text, local)) {
            decimalType = DecLocal;
            return true;
        }
    }
    return false;
}

// ── ColumnAnalyzer ─────────────────────────────────────────────────────────

ColumnAnalyzer::ColumnAnalyzer(const std::string &csvText) {
    _commonStrings[0] = csvText;  // CreationString
    _commonCount = 1;
    prefix = suffix = csvText;

    if (isNullOrWhiteSpace(csvText)) {
        dataType = ColumnType::Empty;
        nullable = true;
        return;
    }

    minSize = maxSize = (int)csvText.size();

    long long iout;
    if (tryParseLong(csvText, &iout)) {
        const EngineConfig &cfg = engineConfig();
        if ((!cfg.convertInitialZerosToNumber && csvText.size() > 1 && csvText[0] == '0') ||
            cfg.maxIntegerStringLength < (int)csvText.size()) {
            dataType = ColumnType::String;
        } else {
            dataType = ColumnType::Integer;
            minInteger = maxInteger = iout;
        }
    } else if (isDecimal(csvText, DecAny))
        dataType = ColumnType::Decimal;
    else
        dataType = ColumnType::String;
}

void ColumnAnalyzer::noteCommonString(const std::string &s) {
    if (_tooManyStrings) return;
    for (int i = 0; i < 10; i++) {
        if (i < _commonCount) {
            if (_commonStrings[i] == s) return;
        } else {
            _commonStrings[i] = s;
            _commonCount = i + 1;
            return;
        }
    }
    _tooManyStrings = true;
}

bool ColumnAnalyzer::hasCommonString(const std::string &s) const {
    for (int i = 0; i < _commonCount; i++)
        if (_commonStrings[i] == s) return true;
    return false;
}

static std::string commonPrefix(const std::string &a, const std::string &b) {
    size_t min = std::min(a.size(), b.size());
    size_t common = 0;
    while (common < min && a[common] == b[common]) common++;
    return a.substr(0, common);
}

static std::string commonSuffix(const std::string &a, const std::string &b) {
    long apos = (long)a.size() - 1;
    long diff = (long)b.size() - (long)a.size();
    while (apos >= 0 && apos + diff >= 0 && a[(size_t)apos] == b[(size_t)(apos + diff)])
        apos--;
    apos++;
    return a.substr((size_t)apos);
}

void ColumnAnalyzer::update(const std::string &csvText) {
    bool csvTypeNullable = csvText.empty();  // C#: IsNullOrEmpty (not whitespace!)
    if (!csvTypeNullable) {
        long long iout;
        const EngineConfig &cfg = engineConfig();
        if (dataType <= ColumnType::Integer && tryParseLong(csvText, &iout)) {
            if ((!cfg.convertInitialZerosToNumber && csvText.size() > 1 && csvText[0] == '0') ||
                cfg.maxIntegerStringLength < (int)csvText.size()) {
                dataType = ColumnType::String;
            } else if (dataType == ColumnType::Integer) {
                minInteger = std::min(minInteger, iout);
                maxInteger = std::max(maxInteger, iout);
            } else {
                minInteger = maxInteger = iout;
                dataType = ColumnType::Integer;
            }
        } else if (dataType <= ColumnType::Decimal && isDecimal(csvText, decimalType))
            dataType = ColumnType::Decimal;
        else
            dataType = ColumnType::String;
    }

    maxSize = std::max(maxSize, (int)csvText.size());
    minSize = std::min(minSize, (int)csvText.size());
    nullable = nullable || csvTypeNullable;

    prefix = commonPrefix(prefix, csvText);
    suffix = commonSuffix(suffix, csvText);

    noteCommonString(csvText);
    valuesAnalyzed++;
}

void ColumnAnalyzer::update(const ColumnAnalyzer &other) {
    dataType = other.dataType > dataType ? other.dataType : dataType;
    maxSize = std::max(maxSize, other.maxSize);
    minSize = std::min(minSize, other.minSize);
    nullable = nullable || other.nullable;

    prefix = commonPrefix(prefix, other.prefix);
    suffix = commonSuffix(suffix, other.suffix);

    decimalType &= other.decimalType;
    if (dataType == ColumnType::Decimal && decimalType == DecNone)
        dataType = ColumnType::String;
    if (dataType == ColumnType::Integer && other.dataType == ColumnType::Integer) {
        if (other.maxInteger > maxInteger) maxInteger = other.maxInteger;
        if (other.minInteger < minInteger) minInteger = other.minInteger;
    }

    noteCommonString(other._commonStrings[0]);
    valuesAnalyzed++;
}

bool ColumnAnalyzer::isSignificantlyDifferent(const ColumnAnalyzer &head) const {
    if (head.dataType == ColumnType::String && dataType != ColumnType::String)
        return true;

    if (head.dataType == ColumnType::Empty && nullable) return false;

    if (head.isNumeric() && isNumeric()) return false;

    if (isSingleValue()) return head.creationString() != creationString();

    if (!prefix.empty())
        return head.creationString().compare(0, prefix.size(), prefix) != 0;

    if (!suffix.empty()) {
        const std::string &h = head.creationString();
        return h.size() < suffix.size() ||
               h.compare(h.size() - suffix.size(), suffix.size(), suffix) != 0;
    }

    if (!_tooManyStrings && valuesAnalyzed > 30 && !hasCommonString(head._commonStrings[0]))
        return true;

    if (maxSize < 10 && head.maxSize > 20) return true;

    if (minSize > 20 && head.maxSize < 10) return true;

    return false;
}

// ── CsvColumnTypes ─────────────────────────────────────────────────────────

CsvColumnTypes::CsvColumnTypes(const Rows &data, const CsvSettings &csvSettings) {
    if (data.empty()) return;  // C# threw; callers guard, keep it safe here

    std::vector<ColumnAnalyzer> headerTypes;
    for (const auto &column : data[0]) headerTypes.emplace_back(column);

    size_t analyzeFrom = 1;
    if (csvSettings.hasHeader == 0) {
        columns = headerTypes;
        analyzeFrom = 0;  // C#: toAnalyze = data (headerTypes already holds row 0,
                          // and the loop below Updates columns with EVERY row
                          // including row 0 — matching the Windows behavior)
    }

    for (size_t r = analyzeFrom; r < data.size(); r++) {
        const auto &cols = data[r];
        for (size_t i = 0; i < cols.size(); i++) {
            if (columns.size() <= i)
                columns.emplace_back(cols[i]);
            else
                columns[i].update(cols[i]);
        }
    }

    if (columns.empty()) {
        // Header-only data with hasHeader != 0: seed with empty analyzers so
        // the name generation below still runs (C# would have indexed past
        // the end here; the guard costs nothing).
        for (size_t i = 0; i < headerTypes.size(); i++) columns.emplace_back(std::string());
    }

    // If some columns only got values sometimes, add empty to represent the
    // other lines
    int firstValues = columns[0].valuesAnalyzed;
    for (size_t i = 1; i < columns.size(); i++)
        if (columns[i].valuesAnalyzed < firstValues) columns[i].update(std::string());

    // If the header has more columns than the data, create empty columns
    while (headerTypes.size() > columns.size()) columns.emplace_back(std::string());

    // If the header has fewer columns than the data, add empty columns just
    // for the header analysis
    while (headerTypes.size() < columns.size()) headerTypes.emplace_back(std::string());

    // If any column's first row is significantly different from the rest of
    // the rows, it has a header
    if (csvSettings.hasHeader >= 0)
        hasHeader = csvSettings.hasHeader == 1;
    else {
        hasHeader = false;
        for (size_t i = 0; i < columns.size(); i++)
            if (columns[i].isSignificantlyDifferent(headerTypes[i])) {
                hasHeader = true;
                break;
            }
    }

    if (csvSettings.hasHeader < 0 && !hasHeader) {
        // We _detected_ that the file has no headers, so the headerTypes need
        // to be merged into the other types
        for (size_t c = 0; c < headerTypes.size(); c++) {
            if (columns.size() <= c)
                columns.push_back(headerTypes[c]);
            else
                columns[c].update(headerTypes[c]);
        }
    }

    // Generate column names
    std::vector<std::string> usedNames;
    size_t namedColumns = csvSettings.fieldNames.size();
    for (size_t z = 0; z < headerTypes.size(); z++) {
        std::string unsafeName;
        if (namedColumns > z)
            unsafeName = csvSettings.fieldNames[z];
        else if (hasHeader)
            unsafeName = headerTypes[z].creationString();

        // Regex.Replace(name, @"[^\w_]", "") — keep word chars; bytes ≥ 0x80
        // (UTF-8 letters) pass through, matching C#'s Unicode \w closely
        // enough for real headers.
        std::string safeName;
        for (char c : unsafeName) {
            unsigned char u = (unsigned char)c;
            if (u >= 0x80 || isalnum(u) || c == '_') safeName += c;
        }
        if (isNullOrWhiteSpace(safeName)) safeName = "Col" + std::to_string(z + 1);
        if (std::find(usedNames.begin(), usedNames.end(), safeName) != usedNames.end()) {
            int c = 2;
            std::string fixedName = safeName + std::to_string(c);
            while (std::find(usedNames.begin(), usedNames.end(), fixedName) != usedNames.end())
                fixedName = safeName + std::to_string(++c);
            safeName = fixedName;
        }
        usedNames.push_back(safeName);
        if (z < columns.size()) columns[z].name = safeName;

        if (!isNullOrWhiteSpace(unsafeName) && unsafeName != safeName)
            columnUnsafeNames.emplace(safeName, unsafeName);
    }
}

}  // namespace cq
