// CsvQuery.macos — SqliteStorage.cpp: SQLite data storage over libsqlite3.
// Port of Database/SQLiteDataStorage.cs + the shared logic from
// DataStorageBase.cs. Table-per-buffer ("T1", "T2", ...) with a view named
// "this" pointing at the active document's table.

#include "SqliteStorage.h"

#include <sqlite3.h>

namespace cq {

// Same pragmas as the Windows plugin (SQLiteDataStorage.PragmaCommands).
static const char *kPragmaCommands[] = {
    "PRAGMA synchronous =  OFF",
    "PRAGMA temp_store =  MEMORY",
    "PRAGMA journal_mode = OFF",
    "PRAGMA locking_mode = EXCLUSIVE",
    "PRAGMA main.page_size = 4096",
    "PRAGMA main.cache_size = 10000",
};

SqliteStorage::SqliteStorage(const std::string &database) {
    if (sqlite3_open(database.c_str(), &_db) != SQLITE_OK) {
        std::string msg = _db ? sqlite3_errmsg(_db) : "out of memory";
        if (_db) sqlite3_close(_db);
        _db = nullptr;
        throw StorageError("Could not open database '" + database + "': " + msg);
    }
    for (const char *cmd : kPragmaCommands) executeNonQuery(cmd);
}

SqliteStorage::~SqliteStorage() {
    if (_db) sqlite3_close(_db);
}

void SqliteStorage::executeNonQuery(const std::string &query) {
    char *err = nullptr;
    if (sqlite3_exec(_db, query.c_str(), nullptr, nullptr, &err) != SQLITE_OK) {
        std::string msg = err ? err : sqlite3_errmsg(_db);
        sqlite3_free(err);
        throw StorageError(msg);
    }
}

void SqliteStorage::testConnection() {
    executeNonQuery("SELECT 2*3");  // DataStorageBase.TestConnection
}

std::string SqliteStorage::createLimitedSelect(int linesToSelect) const {
    return "SELECT * FROM THIS LIMIT " + std::to_string(linesToSelect);
}

void SqliteStorage::setActiveTab(uintptr_t bufferId) {
    auto it = _createdTables.find(bufferId);
    if (it == _createdTables.end()) return;
    executeNonQuery("DROP VIEW IF EXISTS [this]");
    executeNonQuery("CREATE VIEW this AS SELECT * FROM [" + it->second + "]");
}

std::string SqliteStorage::getOrAllocateTableName(uintptr_t bufferId) {
    std::string tableName;
    auto it = _createdTables.find(bufferId);
    if (it != _createdTables.end())
        tableName = it->second;
    else {
        tableName = "T" + std::to_string(++_lastCreatedTableName);
        _createdTables.emplace(bufferId, tableName);
    }
    executeNonQuery("DROP TABLE IF EXISTS [" + tableName + "]");
    return tableName;
}

void SqliteStorage::insertRows(const std::string &insertSql, int columns,
                               const Rows &data, bool skipFirst) {
    executeNonQuery("BEGIN EXCLUSIVE");
    sqlite3_stmt *stmt = nullptr;
    if (sqlite3_prepare_v2(_db, insertSql.c_str(), -1, &stmt, nullptr) != SQLITE_OK) {
        std::string msg = sqlite3_errmsg(_db);
        executeNonQuery("END");
        throw StorageError(msg);
    }
    bool first = true;
    for (const auto &row : data) {
        if (first) {
            first = false;
            if (skipFirst) continue;
        }
        sqlite3_reset(stmt);
        sqlite3_clear_bindings(stmt);
        int index = 0;
        for (const auto &s : row) {
            if (index >= columns) break;  // extra fields beyond the schema are dropped
            sqlite3_bind_text(stmt, ++index, s.c_str(), (int)s.size(), SQLITE_TRANSIENT);
        }
        while (index < columns) sqlite3_bind_null(stmt, ++index);
        int rc = sqlite3_step(stmt);
        if (rc != SQLITE_DONE && rc != SQLITE_ROW) {
            std::string msg = sqlite3_errmsg(_db);
            sqlite3_finalize(stmt);
            executeNonQuery("END");
            throw StorageError(msg);
        }
    }
    sqlite3_finalize(stmt);
    executeNonQuery("END");
}

std::string SqliteStorage::saveData(uintptr_t bufferId, const Rows &data,
                                    const CsvColumnTypes &columnTypes,
                                    bool detectDbColumnTypes) {
    std::string tableName = getOrAllocateTableName(bufferId);

    // Create SQL by string concat — column names were already sanitized to
    // word characters by CsvColumnTypes, and it's all the user's own data.
    std::string createQuery = "CREATE TABLE [" + tableName + "] (";
    bool first = true;
    for (const auto &column : columnTypes.columns) {
        if (first) first = false;
        else createQuery += ", ";
        if (detectDbColumnTypes) {
            createQuery += "[" + column.name + "] ";
            switch (column.dataType) {
                case ColumnType::Empty:   createQuery += " CHAR"; break;
                case ColumnType::Integer: createQuery += " INT"; break;
                case ColumnType::Decimal: createQuery += " FLOAT"; break;
                case ColumnType::String:  createQuery += " CHAR"; break;
            }
            createQuery += column.nullable ? " NULL" : " NOT NULL";
        } else
            createQuery += "[" + column.name + "] CHAR";
    }
    createQuery += ")";
    executeNonQuery("BEGIN EXCLUSIVE");
    executeNonQuery(createQuery);
    executeNonQuery("END");

    int columns = (int)columnTypes.columns.size();
    std::string insertQuery = "INSERT INTO " + tableName + " VALUES (?";
    for (int i = 1; i < columns; i++) insertQuery += ",?";
    insertQuery += ")";

    insertRows(insertQuery, columns, data, columnTypes.hasHeader);

    _unsafeColumnNames[bufferId] = columnTypes.columnUnsafeNames;
    _lastWriteSettings[bufferId] = {insertQuery, columns};
    return tableName;
}

void SqliteStorage::saveMore(uintptr_t bufferId, const Rows &data) {
    auto it = _lastWriteSettings.find(bufferId);
    if (it == _lastWriteSettings.end())
        throw StorageError("Can not save more data - no settings for this file saved");
    insertRows(it->second.first, it->second.second, data, false);
}

void SqliteStorage::saveDone(uintptr_t bufferId) {
    _lastWriteSettings.erase(bufferId);
}

Rows SqliteStorage::executeQuery(const std::string &query, bool includeColumnNames) {
    Rows result;
    sqlite3_stmt *stmt = nullptr;
    if (sqlite3_prepare_v2(_db, query.c_str(), -1, &stmt, nullptr) != SQLITE_OK)
        throw StorageError(sqlite3_errmsg(_db));
    if (!stmt) {
        // Empty statement (whitespace / comment only)
        if (includeColumnNames) result.push_back({});
        return result;
    }

    int columns = sqlite3_column_count(stmt);
    int rc;
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        std::vector<std::string> row;
        row.reserve(columns);
        for (int i = 0; i < columns; i++) {
            const unsigned char *text = sqlite3_column_text(stmt, i);
            row.emplace_back(text ? (const char *)text : "");
        }
        result.push_back(std::move(row));
    }
    if (rc != SQLITE_DONE) {
        std::string msg = sqlite3_errmsg(_db);
        sqlite3_finalize(stmt);
        throw StorageError(msg);
    }

    if (includeColumnNames) {
        // Unlike the CsharpSqlite wrapper (which only knew the column count
        // after the first row), libsqlite3 knows the names up front — so a
        // zero-row result still gets its header row.
        std::vector<std::string> columnNames;
        for (int i = 0; i < columns; i++) {
            const char *name = sqlite3_column_name(stmt, i);
            columnNames.emplace_back(name ? name : "");
        }
        result.insert(result.begin(), std::move(columnNames));
    }

    sqlite3_finalize(stmt);
    return result;
}

const std::map<std::string, std::string> *SqliteStorage::unsafeColumnMaps(
    uintptr_t bufferId) const {
    auto it = _unsafeColumnNames.find(bufferId);
    return it == _unsafeColumnNames.end() ? nullptr : &it->second;
}

}  // namespace cq
