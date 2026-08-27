// CsvQuery.macos — macOS port of the CSV Query plug-in for Notepad++
// (original Windows plugin by jokedst, https://github.com/jokedst/CsvQuery —
// C#/WinForms; this port is a rewrite against the Nextpad++ macOS plugin API).
//
// CsvEngine.h — pure-C++ engine: CSV settings + parser + generator
// (Csv/CsvSettings.cs), separator detection (Csv/CsvAnalyzer.cs), and
// column-type analysis (Csv/CsvColumnAnalyzer.cs + CsvColumnTypes.cs).
// No AppKit dependencies so the whole engine is unit-testable standalone.

#pragma once

#include <map>
#include <string>
#include <vector>

namespace cq {

// ── Engine configuration (the slice of Main.Settings the engine reads) ─────

struct EngineConfig {
    // Settings.Separators — candidate separator chars; the literal sequence
    // "\t" (backslash-t) stands for a tab, exactly like the Windows ini value.
    std::string separators = ",;|\\t";
    bool convertInitialZerosToNumber = false;
    int maxIntegerStringLength = 10;
    // The user's locale, for the DecimalTypes::Local parse (C# used
    // NumberFormatInfo.CurrentInfo). The plugin fills these from NSLocale.
    std::string localeDecimalSep = ".";
    std::string localeGroupSep = ",";
    std::string localeCurrencySymbol = "$";
};

EngineConfig &engineConfig();

// ── CsvSettings (Csv/CsvSettings.cs + W3CSettings.cs) ──────────────────────

using Rows = std::vector<std::vector<std::string>>;

struct CsvSettings {
    char separator = '\0';
    char commentChar = '\0';
    bool useQuotes = true;
    int hasHeader = -1;               // C# bool?: -1 unknown, 0 no, 1 yes
    bool isFixedWidth = false;        // C# FieldWidths != null
    std::vector<int> fieldWidths;     // last entry -1 = "the rest of the line"
    std::vector<std::string> fieldNames;  // W3C logs / XML mode
    std::string xmlLineElement;       // non-empty → XML mode (parsed in ObjC++
                                      // via NSXMLParser, see XmlSettingsMac)

    // Csv/CsvSettings.cs Parse — ParseCustom for separator files,
    // the fixed-width path of ParseVB for fixed-width files.
    // XML-mode settings must not be passed here (the caller dispatches).
    Rows parse(const std::string &text) const;

    // Csv/CsvSettings.cs GenerateToStream. `eol` is the line terminator for
    // the generated text (the Windows StreamWriter always wrote CRLF; the
    // port matches the target document's EOL mode instead).
    std::string generate(const std::vector<std::string> &columns,
                         const Rows &rows,
                         const std::map<std::string, std::string> *headerAlias,
                         const std::string &eol) const;
};

// ── CsvAnalyzer (Csv/CsvAnalyzer.cs) ───────────────────────────────────────

// W3C-log detection + character-frequency-variance separator detection +
// fixed-width detection. XML detection (Settings.ParseXmlFiles) lives in the
// ObjC++ layer; the caller tries it between W3C and frequency analysis just
// like the Windows Analyze() did.
CsvSettings analyze(const std::string &text);

// Just the W3C header sniff of Analyze (so the ObjC++ wrapper can keep the
// exact Windows ordering: W3C → XML → frequency analysis).
bool detectW3C(const std::string &text, CsvSettings *out);
// Just the frequency/fixed-width analysis of Analyze (no W3C, no XML).
CsvSettings analyzeFrequency(const std::string &text);

// The fixed-width column detection on its own (used when the user checks
// "Is fixed-width file" manually, where Windows had no widths to work with).
std::vector<int> detectFieldWidths(const std::string &text);

// ── Column type analysis (Csv/ColumnType.cs, CsvColumnAnalyzer.cs) ─────────

enum class ColumnType { Empty = 0, Integer = 1, Decimal = 2, String = 4 };

enum DecimalTypes : unsigned char {
    DecNone = 0,
    DecInvariant = 1,
    DecComma = 2,
    DecLocal = 4,
    DecAny = DecInvariant | DecComma | DecLocal,
};

class ColumnAnalyzer {
public:
    ColumnType dataType = ColumnType::Empty;
    unsigned char decimalType = DecAny;
    int minSize = 0;
    int maxSize = 0;
    bool nullable = false;
    std::string prefix;
    std::string suffix;
    int valuesAnalyzed = 1;
    long long minInteger = 0;
    long long maxInteger = 0;
    std::string name;

    explicit ColumnAnalyzer(const std::string &csvText);

    const std::string &creationString() const { return _commonStrings[0]; }
    bool isSingleValue() const { return _commonCount < 2; }
    bool isNumeric() const {
        return dataType == ColumnType::Integer || dataType == ColumnType::Decimal;
    }

    void update(const std::string &csvText);
    void update(const ColumnAnalyzer &other);
    bool isSignificantlyDifferent(const ColumnAnalyzer &head) const;

private:
    // C# _commonStrings[10] — the first ≤10 distinct values seen.
    std::string _commonStrings[10];
    int _commonCount = 0;
    bool _tooManyStrings = false;

    bool isDecimal(const std::string &text, unsigned char allowedTypes);
    void noteCommonString(const std::string &s);
    bool hasCommonString(const std::string &s) const;
};

// CsvColumnTypes.cs — header detection + safe column-name generation.
class CsvColumnTypes {
public:
    bool hasHeader = false;
    std::vector<ColumnAnalyzer> columns;
    std::map<std::string, std::string> columnUnsafeNames;  // safe → original

    CsvColumnTypes(const Rows &data, const CsvSettings &settings);
};

// ── shared helpers ─────────────────────────────────────────────────────────

// C# StringReader.ReadLine over `text` starting at *pos; returns false at end.
bool readLine(const std::string &text, size_t *pos, std::string *line);

// C# long.TryParse (NumberStyles.Integer: leading/trailing ws, leading sign).
bool tryParseLong(const std::string &s, long long *out);

}  // namespace cq
