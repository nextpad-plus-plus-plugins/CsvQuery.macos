// CsvQuery.macos — CsvEngine.cpp: CsvSettings parse/generate + shared helpers.
// Faithful port of Csv/CsvSettings.cs (ParseCustom + the fixed-width branch of
// ParseVB) and the relevant pieces of Tools/Extensions.cs.

#include "CsvEngine.h"

#include <cctype>
#include <climits>

namespace cq {

EngineConfig &engineConfig() {
    static EngineConfig cfg;
    return cfg;
}

// ── helpers ────────────────────────────────────────────────────────────────

// ASCII-only whitespace test (the parser operates on UTF-8 bytes; multi-byte
// characters must never be treated as whitespace).
static bool isWs(char c) {
    unsigned char u = (unsigned char)c;
    return u < 0x80 && isspace(u);
}

bool readLine(const std::string &text, size_t *pos, std::string *line) {
    size_t i = *pos;
    if (i >= text.size()) return false;
    size_t start = i;
    while (i < text.size() && text[i] != '\r' && text[i] != '\n') i++;
    line->assign(text, start, i - start);
    if (i < text.size()) {
        if (text[i] == '\r' && i + 1 < text.size() && text[i + 1] == '\n') i++;
        i++;
    }
    *pos = i;
    return true;
}

bool tryParseLong(const std::string &s, long long *out) {
    size_t i = 0, n = s.size();
    while (i < n && isWs(s[i])) i++;
    bool neg = false;
    if (i < n && (s[i] == '+' || s[i] == '-')) neg = (s[i++] == '-');
    if (i >= n || !isdigit((unsigned char)s[i])) return false;
    unsigned long long v = 0;
    const unsigned long long limit =
        neg ? (unsigned long long)LLONG_MAX + 1 : (unsigned long long)LLONG_MAX;
    while (i < n && isdigit((unsigned char)s[i])) {
        unsigned d = (unsigned)(s[i] - '0');
        if (v > (limit - d) / 10) return false;  // overflow → C# TryParse false
        v = v * 10 + d;
        i++;
    }
    while (i < n && isWs(s[i])) i++;
    if (i != n) return false;
    *out = neg ? -(long long)v : (long long)v;
    return true;
}

// C# Extensions.TrimEnd(StringBuilder, stopAt) — trim trailing whitespace but
// never below index `stopAt` (protects the inside of a closed quote).
static void trimEndFrom(std::string &sb, size_t stopAt) {
    size_t len = sb.size();
    while (len > stopAt && isWs(sb[len - 1])) len--;
    sb.resize(len);
}

// ── ParseCustom (Csv/CsvSettings.cs) ───────────────────────────────────────

static Rows parseCustom(const CsvSettings &st, const std::string &text) {
    Rows rows;
    size_t i = 0;
    const size_t n = text.size();
    size_t quoteEnd = 0;
    bool inQuotes = false;
    std::vector<std::string> cols;
    std::string sb;
    const char qualifier = st.useQuotes ? '"' : '\0';

    while (i < n) {
        const char c = text[i++];

        if (c == '\n' || c == '\r') {
            // If it's a \r\n combo consume the \n part and throw it away.
            if (c == '\r' && i < n && text[i] == '\n') i++;

            if (inQuotes) {
                if (c == '\r') sb += '\r';
                sb += '\n';
            } else {
                if (!cols.empty() || !sb.empty()) {
                    trimEndFrom(sb, quoteEnd);
                    cols.push_back(sb);
                    sb.clear();
                    quoteEnd = 0;
                }
                if (!cols.empty()) rows.push_back(std::move(cols));
                cols.clear();
            }
        } else if (sb.empty() && !inQuotes) {
            if (qualifier != '\0' && c == qualifier)
                inQuotes = true;
            else if (c == st.separator) {
                cols.push_back(sb);
                quoteEnd = 0;
            } else if (isWs(c)) {
                // Ignore leading whitespace
            } else if (st.commentChar != '\0' && c == st.commentChar) {
                // Read to end of line
                while (i < n && text[i] != '\n') i++;
                if (i < n) i++;
            } else
                sb += c;
        } else if (c == st.separator) {
            if (inQuotes)
                sb += st.separator;
            else {
                trimEndFrom(sb, quoteEnd);
                cols.push_back(sb);
                sb.clear();
                quoteEnd = 0;
            }
        } else if (qualifier != '\0' && c == qualifier) {
            if (inQuotes) {
                if (i < n && text[i] == qualifier) {
                    i++;
                    sb += qualifier;
                } else {
                    inQuotes = false;
                    quoteEnd = sb.size();
                }
            } else
                sb += c;
        } else
            sb += c;
    }

    if (!cols.empty() || !sb.empty()) {
        trimEndFrom(sb, quoteEnd);
        cols.push_back(sb);
    }
    if (!cols.empty()) rows.push_back(std::move(cols));
    return rows;
}

// ── Fixed-width parse (the ParseVB / TextFieldParser fixed-width path) ─────

static void trimBoth(std::string &s) {
    size_t b = 0, e = s.size();
    while (b < e && isWs(s[b])) b++;
    while (e > b && isWs(s[e - 1])) e--;
    s = s.substr(b, e - b);
}

static Rows parseFixedWidth(const CsvSettings &st, const std::string &text) {
    Rows rows;
    std::vector<int> widths = st.fieldWidths;
    if (widths.empty()) {
        // Windows had no way to reach this state with usable widths (the
        // manual dialog produced an empty list, which TextFieldParser
        // rejected); the port detects the widths from the text instead.
        widths = detectFieldWidths(text);
        if (widths.empty()) return rows;
    }

    size_t pos = 0;
    std::string line;
    while (readLine(text, &pos, &line)) {
        if (line.empty()) continue;
        // TextFieldParser: a line whose first non-blank char is a comment
        // token is skipped.
        if (st.commentChar != '\0') {
            size_t fb = 0;
            while (fb < line.size() && isWs(line[fb])) fb++;
            if (fb < line.size() && line[fb] == st.commentChar) continue;
        }
        std::vector<std::string> cols;
        size_t at = 0;
        for (size_t f = 0; f < widths.size(); f++) {
            std::string field;
            if (widths[f] < 0 || f + 1 == widths.size()) {
                field = at < line.size() ? line.substr(at) : std::string();
                at = line.size();
            } else {
                size_t w = (size_t)widths[f];
                field = at < line.size() ? line.substr(at, w) : std::string();
                at += w;
            }
            trimBoth(field);  // TextFieldParser TrimWhiteSpace default
            cols.push_back(field);
        }
        rows.push_back(std::move(cols));
    }
    return rows;
}

Rows CsvSettings::parse(const std::string &text) const {
    if (isFixedWidth) return parseFixedWidth(*this, text);
    return parseCustom(*this, text);
}

// ── Generation (Csv/CsvSettings.cs GenerateToStream + Escape) ──────────────

static void escapeTo(std::string &out, const std::string &text, char separator) {
    if (text.empty()) return;
    bool needsQuoting = isWs(text.front()) || isWs(text.back());
    if (!needsQuoting)
        for (char c : text)
            if (c == separator || c == '\r' || c == '\n' || c == '"') {
                needsQuoting = true;
                break;
            }
    if (!needsQuoting) {
        out += text;
        return;
    }
    out += '"';
    for (char c : text) {
        if (c == '"') out += '"';
        out += c;
    }
    out += '"';
}

std::string CsvSettings::generate(const std::vector<std::string> &columns,
                                  const Rows &rows,
                                  const std::map<std::string, std::string> *headerAlias,
                                  const std::string &eol) const {
    std::string out;
    if (hasHeader != 0) {  // C#: this.HasHeader ?? true
        bool first = true;
        for (const auto &col : columns) {
            if (first) first = false;
            else out += separator;
            const std::string *name = &col;
            if (headerAlias) {
                auto it = headerAlias->find(col);
                if (it != headerAlias->end()) name = &it->second;
            }
            escapeTo(out, *name, separator);
        }
        out += eol;
    }
    for (const auto &row : rows) {
        bool first = true;
        for (const auto &cell : row) {
            if (first) first = false;
            else out += separator;
            escapeTo(out, cell, separator);
        }
        out += eol;
    }
    return out;
}

}  // namespace cq
