// CsvQuery.macos — CqSettings.h: plugin settings (Settings.cs +
// PluginInfrastructure/SettingsBase.cs + PluginStorage.cs).
// Persisted to <plugins-config>/CsvQuery.ini with the same section/key names
// and True/False literals the Windows plugin wrote, so an ini copied over
// from Windows just works.

#pragma once

#include "NppPluginInterfaceMac.h"

#include <string>

struct CqSettings {
    // [General]
    bool debugMode = false;                    // DebugMode
    std::string separators = ",;|\\t";         // Separators ("\t" = tab)
    bool saveQueryCache = true;                // SaveQueryCache
    bool convertInitialZerosToNumber = false;  // ConvertInitialZerosToNumber
    int maxIntegerStringLength = 10;           // MaxIntegerStringLength
    bool useNppStyling = false;                // UseNppStyling
    bool parseXmlFiles = false;                // ParseXmlFiles
    // [Generation]
    std::string defaultSeparator = ",";        // DefaultSeparator
    std::string defaultQuoteChar = "\"";       // DefaultQuoteChar (unused by
                                               // the Windows code too; kept
                                               // for ini parity)
    bool useOriginalColumnHeadersOnGeneratedCsv = true;
    // [SQL]
    std::string storageProvider = "SQLite";    // StorageProvider — MSSQL is
                                               // Windows-only, not ported
    std::string database = ":memory:";         // Database
    bool detectDbColumnTypes = false;          // DetectDbColumnTypes
};

CqSettings &cqSettings();

void cqSettingsInit(NppData *npp);
void cqSettingsLoad();
void cqSettingsSave();

// Push the engine-relevant slice into cq::engineConfig() (incl. NSLocale
// number-format info for the DecimalTypes::Local parse).
void cqApplyEngineConfig();

// <plugins-config>/CsvQuery/<filename> with the directory created —
// PluginStorageBase.GetFullPath. Empty string if the host has no config dir.
std::string cqStoragePath(const std::string &filename);

// C# "&Separator".Unescape(): "\t" → tab, otherwise first char ('\0' if empty).
char cqUnescapeSeparator(const std::string &s);
