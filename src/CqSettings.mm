// CsvQuery.macos — CqSettings.mm: ini-backed settings, Windows-format parity.

#import <Foundation/Foundation.h>

#include "CqSettings.h"
#include "engine/CsvEngine.h"

#include <fstream>
#include <map>
#include <sstream>

static NppData *sNpp = nullptr;

CqSettings &cqSettings() {
    static CqSettings s;
    return s;
}

void cqSettingsInit(NppData *npp) { sNpp = npp; }

static std::string configDir() {
    if (!sNpp) return "";
    char buf[1024] = {0};
    sNpp->_sendMessage(sNpp->_nppHandle, NPPM_GETPLUGINSCONFIGDIR,
                       sizeof(buf) - 1, (intptr_t)buf);
    return buf;
}

static std::string iniPath() {
    std::string dir = configDir();
    return dir.empty() ? "" : dir + "/CsvQuery.ini";
}

std::string cqStoragePath(const std::string &filename) {
    std::string dir = configDir();
    if (dir.empty()) return "";
    NSString *sub = [NSString stringWithFormat:@"%s/CsvQuery", dir.c_str()];
    [[NSFileManager defaultManager] createDirectoryAtPath:sub
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return std::string(sub.UTF8String) + "/" + filename;
}

char cqUnescapeSeparator(const std::string &s) {
    if (s == "\\t") return '\t';
    return s.empty() ? '\0' : s[0];
}

// ── ini I/O (SettingsBase.cs format) ───────────────────────────────────────

static std::string trim(const std::string &s) {
    size_t b = s.find_first_not_of(" \t\r\n");
    if (b == std::string::npos) return "";
    size_t e = s.find_last_not_of(" \t\r\n");
    return s.substr(b, e - b + 1);
}

static bool parseBool(const std::string &v, bool fallback) {
    std::string t;
    for (char c : trim(v)) t += (char)tolower((unsigned char)c);
    if (t == "true" || t == "1") return true;
    if (t == "false" || t == "0") return false;
    return fallback;
}

void cqSettingsLoad() {
    std::string path = iniPath();
    if (path.empty()) return;
    std::ifstream in(path);
    if (!in) return;

    // section.key → value (values keep inner whitespace, comments dropped)
    std::map<std::string, std::string> kv;
    std::string line, section = "General";
    while (std::getline(in, line)) {
        line = trim(line);
        if (line.empty() || line[0] == ';' || line[0] == '#') continue;
        if (line.front() == '[' && line.back() == ']') {
            section = line.substr(1, line.size() - 2);
            continue;
        }
        size_t eq = line.find('=');
        if (eq == std::string::npos) continue;
        kv[section + "." + trim(line.substr(0, eq))] = trim(line.substr(eq + 1));
    }

    CqSettings &s = cqSettings();
    auto get = [&](const char *key, const std::string &fallback) {
        auto it = kv.find(key);
        return it == kv.end() || it->second.empty() ? fallback : it->second;
    };
    auto getBool = [&](const char *key, bool fallback) {
        auto it = kv.find(key);
        return it == kv.end() ? fallback : parseBool(it->second, fallback);
    };

    s.debugMode = getBool("General.DebugMode", s.debugMode);
    s.separators = get("General.Separators", s.separators);
    s.saveQueryCache = getBool("General.SaveQueryCache", s.saveQueryCache);
    s.convertInitialZerosToNumber =
        getBool("General.ConvertInitialZerosToNumber", s.convertInitialZerosToNumber);
    {
        auto it = kv.find("General.MaxIntegerStringLength");
        if (it != kv.end()) {
            try { s.maxIntegerStringLength = std::stoi(it->second); } catch (...) {}
        }
    }
    s.useNppStyling = getBool("General.UseNppStyling", s.useNppStyling);
    s.parseXmlFiles = getBool("General.ParseXmlFiles", s.parseXmlFiles);

    s.defaultSeparator = get("Generation.DefaultSeparator", s.defaultSeparator);
    s.defaultQuoteChar = get("Generation.DefaultQuoteChar", s.defaultQuoteChar);
    s.useOriginalColumnHeadersOnGeneratedCsv =
        getBool("Generation.UseOriginalColumnHeadersOnGeneratedCsv",
                s.useOriginalColumnHeadersOnGeneratedCsv);

    // MSSQL can't exist on macOS — silently fall back to SQLite.
    std::string provider = get("SQL.StorageProvider", s.storageProvider);
    s.storageProvider = "SQLite";
    (void)provider;
    s.database = get("SQL.Database", s.database);
    s.detectDbColumnTypes = getBool("SQL.DetectDbColumnTypes", s.detectDbColumnTypes);

    cqApplyEngineConfig();
}

void cqSettingsSave() {
    std::string path = iniPath();
    if (path.empty()) return;
    const CqSettings &s = cqSettings();
    auto b = [](bool v) { return v ? "True" : "False"; };

    std::ostringstream out;
    out << "; CsvQuery settings file\n\n";
    out << "[General]\n";
    out << "; If true converts strings starting with zeroes (e.g. 0014) to numbers\n";
    out << "ConvertInitialZerosToNumber=" << b(s.convertInitialZerosToNumber) << "\n";
    out << "; In debugmode extra diagnostics are output\n";
    out << "DebugMode=" << b(s.debugMode) << "\n";
    out << "; Maximum length of a numeric string before it's considered a string instead\n";
    out << "MaxIntegerStringLength=" << s.maxIntegerStringLength << "\n";
    out << "; (Experimental) Read XML files and try to find line-similar entries\n";
    out << "ParseXmlFiles=" << b(s.parseXmlFiles) << "\n";
    out << "; Saves the query cache to disk between boots\n";
    out << "SaveQueryCache=" << b(s.saveQueryCache) << "\n";
    out << "; Separators that are detected automatically\n";
    out << "Separators=" << s.separators << "\n";
    out << "; Use colors from Notepad++ theme\n";
    out << "UseNppStyling=" << b(s.useNppStyling) << "\n";
    out << "\n[Generation]\n";
    out << "; Default quote escape character when quotes exists inside text\n";
    out << "DefaultQuoteChar=" << s.defaultQuoteChar << "\n";
    out << "; Default separators when generating CSV\n";
    out << "DefaultSeparator=" << s.defaultSeparator << "\n";
    out << "; Use original headers when generating a new CSV (only works on THIS-queries)\n";
    out << "UseOriginalColumnHeadersOnGeneratedCsv="
        << b(s.useOriginalColumnHeadersOnGeneratedCsv) << "\n";
    out << "\n[SQL]\n";
    out << "; For SQLite a file path or ':memory:' for in-memory database\n";
    out << "Database=" << s.database << "\n";
    out << "; If true guesses the column types when creating database table\n";
    out << "DetectDbColumnTypes=" << b(s.detectDbColumnTypes) << "\n";
    out << "; SQL provider for data storage (macOS: SQLite only)\n";
    out << "StorageProvider=" << s.storageProvider << "\n";

    std::ofstream f(path, std::ios::trunc);
    if (f) f << out.str();
}

void cqApplyEngineConfig() {
    const CqSettings &s = cqSettings();
    cq::EngineConfig &cfg = cq::engineConfig();
    cfg.separators = s.separators;
    cfg.convertInitialZerosToNumber = s.convertInitialZerosToNumber;
    cfg.maxIntegerStringLength = s.maxIntegerStringLength;

    NSLocale *loc = [NSLocale currentLocale];
    cfg.localeDecimalSep = loc.decimalSeparator.UTF8String ?: ".";
    cfg.localeGroupSep = loc.groupingSeparator.UTF8String ?: ",";
    cfg.localeCurrencySymbol = loc.currencySymbol.UTF8String ?: "$";
}
