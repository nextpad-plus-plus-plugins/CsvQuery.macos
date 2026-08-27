// CsvQuery.macos — CsvAnalyzer.cpp: separator/quote/fixed-width detection.
// Faithful port of Csv/CsvAnalyzer.cs (character-frequency variance analysis,
// W3C extended-log detection, fixed-width detection). The XML sniff
// (Settings.ParseXmlFiles) lives in XmlSettingsMac.mm; callers keep the
// Windows ordering W3C → XML → frequency analysis.

#include "CsvEngine.h"

#include <algorithm>
#include <cctype>

namespace cq {

// Insertion-ordered char counter — C# Dictionary<char,int> enumerates in
// insertion order and the detection heuristics depend on that for ties.
struct CharCounts {
    int counts[256] = {0};
    std::vector<unsigned char> order;  // chars in first-seen order

    void increase(unsigned char c) {
        if (counts[c]++ == 0) order.push_back(c);
    }
    int get(unsigned char c) const { return counts[c]; }
};

static bool isWsA(char c) {
    unsigned char u = (unsigned char)c;
    return u < 0x80 && isspace(u);
}

// ── GetSeparatorFromVariance ───────────────────────────────────────────────

// `variances` is in the same first-seen order as occurrences.order.
static char separatorFromVariance(const std::vector<std::pair<unsigned char, float>> &variances,
                                  const CharCounts &occurrences, int lineCount,
                                  int *uncertainty) {
    std::string preferred = engineConfig().separators;
    // Replace literal "\t" with a tab (Settings.Separators ini convention).
    for (size_t p; (p = preferred.find("\\t")) != std::string::npos;)
        preferred.replace(p, 2, "\t");

    *uncertainty = 0;

    // Optimistic: preferred separator with 0 variance, most occurrences wins.
    {
        char best = '\0';
        int bestOcc = -1;
        for (const auto &v : variances)
            if (v.second == 0.0f && preferred.find((char)v.first) != std::string::npos &&
                occurrences.get(v.first) > bestOcc) {
                best = (char)v.first;
                bestOcc = occurrences.get(v.first);
            }
        if (bestOcc >= 0) return best;
    }

    (*uncertainty)++;

    // Sort by variance ascending, stable (ties keep first-seen order).
    auto sorted = variances;
    std::stable_sort(sorted.begin(), sorted.end(),
                     [](const auto &a, const auto &b) { return a.second < b.second; });

    // Best char that exists on all lines — is it a preferred separator?
    const std::pair<unsigned char, float> *best = nullptr;
    for (const auto &v : sorted)
        if (occurrences.get(v.first) >= lineCount) {
            best = &v;
            break;
        }
    if (best && preferred.find((char)best->first) != std::string::npos)
        return (char)best->first;
    (*uncertainty)++;

    // No? Second best?
    const std::pair<unsigned char, float> *second = nullptr;
    {
        int seen = 0;
        for (const auto &v : sorted)
            if (occurrences.get(v.first) >= lineCount && ++seen == 2) {
                second = &v;
                break;
            }
    }
    if (second && preferred.find((char)second->first) != std::string::npos)
        return (char)second->first;
    (*uncertainty)++;

    // Ok, screw the preferred separators: any other perfect separator that is
    // common (at least ~2 per line)?
    {
        char bestC = '\0';
        int bestOcc = -1;
        for (const auto &v : variances)
            if (v.second == 0.0f && occurrences.get(v.first) >= lineCount * 2 &&
                occurrences.get(v.first) > bestOcc) {
                bestC = (char)v.first;
                bestOcc = occurrences.get(v.first);
            }
        if (bestOcc >= 0) return bestC;
    }

    (*uncertainty)++;
    return '\0';
}

// ── W3C extended log detection ─────────────────────────────────────────────

bool detectW3C(const std::string &text, CsvSettings *out) {
    if (text.empty() || text[0] != '#') return false;

    // headers: "#Key: value" lines at the top (keys case-insensitive)
    std::map<std::string, std::string> headers;
    auto lower = [](std::string s) {
        for (auto &c : s) c = (char)tolower((unsigned char)c);
        return s;
    };

    size_t pos = 0;
    std::string line;
    bool haveLine = false;
    while ((haveLine = readLine(text, &pos, &line))) {
        // Regex ^#([^:]*):\s*(.*)$
        if (line.empty() || line[0] != '#') break;
        size_t colon = line.find(':');
        if (colon == std::string::npos) break;
        std::string key = line.substr(1, colon - 1);
        size_t vs = colon + 1;
        while (vs < line.size() && isWsA(line[vs])) vs++;
        headers.emplace(lower(key), line.substr(vs));
    }
    if (!headers.count("version") || !headers.count("fields") || !haveLine)
        return false;

    // Ok, fairly sure this is a w3c log... field names = Fields split on
    // whitespace (Regex.Split on \s — consecutive whitespace yields empties).
    CsvSettings result;
    result.commentChar = '#';   // W3CSettings ctor
    result.hasHeader = 0;
    const std::string &fields = headers["fields"];
    {
        std::string cur;
        for (char c : fields) {
            if (isWsA(c)) {
                result.fieldNames.push_back(cur);
                cur.clear();
            } else
                cur += c;
        }
        result.fieldNames.push_back(cur);
    }

    // Check separator on the first data line.
    int spaces = 0, tabs = 0;
    for (char t : line) {
        if (t == ' ') spaces++;
        if (t == '\t') tabs++;
    }
    int nFields = (int)result.fieldNames.size();
    if (tabs == nFields - 1) result.separator = '\t';
    else if (spaces == nFields - 1) result.separator = ' ';
    else if (tabs > spaces && tabs < nFields) result.separator = '\t';
    else if (spaces < nFields && spaces > 1) result.separator = ' ';
    else return false;

    *out = result;
    return true;
}

// ── Fixed-width detection helpers ──────────────────────────────────────────

// The bigSpaces part of Analyze: positions where runs of ≥2 spaces occur, per
// line, over the first ~22 non-empty lines. Returns widths or empty.
static std::vector<int> fieldWidthsFromBigSpaces(const std::map<int, int> &bigSpaces,
                                                 int lineCount) {
    std::vector<int> common;  // positions present in every line, ascending
    for (const auto &kv : bigSpaces)
        if (kv.second == lineCount) common.push_back(kv.first);

    int lastValue = 0, lastStart = 0;
    std::vector<int> widths;
    for (int space : common) {
        if (space != lastValue + 1) {
            widths.push_back(space - lastStart);
            lastStart = space;
        }
        lastValue = space;
    }
    if (widths.size() < 3) return {};
    widths.push_back(-1);  // Last column gets "the rest"
    return widths;
}

std::vector<int> detectFieldWidths(const std::string &text) {
    std::map<int, int> bigSpaces;
    size_t pos = 0;
    std::string line;
    int lineCount = 0;
    while (readLine(text, &pos, &line)) {
        if (line.empty()) continue;
        int spaces = 0, i = 0;
        for (char c : line) {
            if (c == ' ') {
                if (++spaces >= 2) bigSpaces[i]++;
            } else
                spaces = 0;
            i++;
        }
        if (lineCount++ > 20) break;
    }
    return fieldWidthsFromBigSpaces(bigSpaces, lineCount);
}

// ── Frequency analysis (the body of Analyze) ───────────────────────────────

CsvSettings analyzeFrequency(const std::string &csvString) {
    size_t pos = 0;
    std::string line;
    int lineCount = 0, linesQuoted = 0;
    std::vector<CharCounts> frequencies;
    CharCounts occurrences;
    std::vector<CharCounts> frequenciesQuoted;
    CharCounts occurrencesQuoted;
    std::map<int, int> bigSpaces;
    bool inQuotes = false;
    CharCounts letterFrequencyQuoted;

    while (readLine(csvString, &pos, &line)) {
        if (line.empty()) continue;
        CharCounts letterFrequency;
        int spaces = 0, i = 0;
        for (char cc : line) {
            unsigned char c = (unsigned char)cc;
            letterFrequency.increase(c);
            occurrences.increase(c);

            if (c == '"')
                inQuotes = !inQuotes;
            else if (!inQuotes) {
                letterFrequencyQuoted.increase(c);
                occurrencesQuoted.increase(c);
            }

            if (c == ' ') {
                if (++spaces >= 2) bigSpaces[i]++;
            } else
                spaces = 0;
            i++;
        }

        frequencies.push_back(letterFrequency);
        if (!inQuotes) {
            frequenciesQuoted.push_back(letterFrequencyQuoted);
            letterFrequencyQuoted = CharCounts();
            linesQuoted++;
        }

        if (lineCount++ > 20) break;
    }

    // Then check the variance on the frequency of each char (in first-seen
    // order, matching the C# Dictionary enumeration).
    auto calcVariances = [](const CharCounts &occ, const std::vector<CharCounts> &freqs,
                            int divisor, int meanDivisor) {
        // IEEE float division (mean/variance may become inf/NaN on empty
        // input) — same as the C# float arithmetic, so no zero guards.
        std::vector<std::pair<unsigned char, float>> variances;
        for (unsigned char c : occ.order) {
            float mean = (float)occ.get(c) / (float)meanDivisor;
            float variance = 0;
            for (const auto &f : freqs) {
                float d = (float)f.get(c) - mean;
                variance += d * d;
            }
            variance /= (float)divisor;
            variances.emplace_back(c, variance);
        }
        return variances;
    };
    // NB: the Windows code divides the QUOTED variances by lineCount (not
    // linesQuoted) — kept for parity.
    auto variances = calcVariances(occurrences, frequencies, lineCount, lineCount);
    auto variancesQuoted =
        calcVariances(occurrencesQuoted, frequenciesQuoted, lineCount, linesQuoted);

    CsvSettings result;
    int uncertainty = 0, uncertaintyQuoted = 0;
    result.separator =
        separatorFromVariance(variances, occurrences, lineCount, &uncertainty);
    char separatorQuoted = separatorFromVariance(variancesQuoted, occurrencesQuoted,
                                                 linesQuoted, &uncertaintyQuoted);
    if (uncertaintyQuoted < uncertainty)
        result.separator = separatorQuoted;
    else if (uncertainty < uncertaintyQuoted ||
             (uncertainty == uncertaintyQuoted && lineCount > linesQuoted))
        result.useQuotes = false;  // It was better ignoring quotes!

    if (result.separator != '\0') return result;

    // Failed to detect separator. Could it be a fixed-width file?
    auto widths = fieldWidthsFromBigSpaces(bigSpaces, lineCount);
    if (widths.empty()) return result;  // unlikely fixed width
    result.fieldWidths = widths;
    result.isFixedWidth = true;
    return result;
}

CsvSettings analyze(const std::string &text) {
    CsvSettings w3c;
    if (detectW3C(text, &w3c)) return w3c;
    return analyzeFrequency(text);
}

}  // namespace cq
