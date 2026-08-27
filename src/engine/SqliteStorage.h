// CsvQuery.macos — SqliteStorage.h: the data storage layer.
// Port of Database/DataStorageBase.cs + SQLiteDataStorage.cs, backed by the
// system libsqlite3 instead of the vendored ~120k-line CsharpSqlite the
// Windows plugin embedded. MssqlDataStorage is Windows-only (trusted
// connection to a local MSSQL instance) and is not ported.

#pragma once

#include <cstdint>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

#include "CsvEngine.h"

struct sqlite3;

namespace cq {

// C# DataStorageException — query errors carrying the SQLite message.
struct StorageError : std::runtime_error {
    explicit StorageError(const std::string &msg) : std::runtime_error(msg) {}
};

class SqliteStorage {
public:
    // database = ":memory:" or a file path (Settings.Database). Throws
    // StorageError if the database cannot be opened.
    explicit SqliteStorage(const std::string &database = ":memory:");
    ~SqliteStorage();
    SqliteStorage(const SqliteStorage &) = delete;
    SqliteStorage &operator=(const SqliteStorage &) = delete;

    // Ensures the view "this" points to the given document's table.
    void setActiveTab(uintptr_t bufferId);

    // Save parsed data; returns the table name ("T1", "T2", ...). Skips the
    // first row when columnTypes.hasHeader. detectDbColumnTypes mirrors
    // Settings.DetectDbColumnTypes.
    std::string saveData(uintptr_t bufferId, const Rows &data,
                         const CsvColumnTypes &columnTypes, bool detectDbColumnTypes);

    // Continue saving rows after saveData (the >10000-row chunk path).
    void saveMore(uintptr_t bufferId, const Rows &data);
    void saveDone(uintptr_t bufferId);

    // Executes a query; when includeColumnNames the first row is the column
    // names. Throws StorageError with the SQLite message on failure.
    Rows executeQuery(const std::string &query, bool includeColumnNames);
    void executeNonQuery(const std::string &query);
    void testConnection();  // throws on failure

    std::string createLimitedSelect(int linesToSelect) const;

    // Original (pre-sanitation) column headers for a buffer, or nullptr.
    const std::map<std::string, std::string> *unsafeColumnMaps(uintptr_t bufferId) const;

    bool hasTableFor(uintptr_t bufferId) const {
        return _createdTables.count(bufferId) != 0;
    }

private:
    sqlite3 *_db = nullptr;
    std::map<uintptr_t, std::string> _createdTables;
    std::map<uintptr_t, std::map<std::string, std::string>> _unsafeColumnNames;
    // C# _lastWriteSettings: insert SQL + column count per buffer.
    std::map<uintptr_t, std::pair<std::string, int>> _lastWriteSettings;
    int _lastCreatedTableName = 0;

    std::string getOrAllocateTableName(uintptr_t bufferId);
    void insertRows(const std::string &insertSql, int columns, const Rows &data,
                    bool skipFirst);
};

}  // namespace cq
