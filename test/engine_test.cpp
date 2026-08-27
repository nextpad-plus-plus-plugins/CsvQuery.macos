// CsvQuery.macos — engine_test.cpp: standalone tests for the pure-C++ engine
// (parser, analyzer, column types, SQLite storage). Build via the
// `engine_test` CMake target; exits nonzero on failure.

#include <cstdio>
#include <string>

#include "CsvEngine.h"
#include "SqliteStorage.h"

static int failures = 0;
static int checks = 0;

#define CHECK(cond)                                                     \
    do {                                                                \
        checks++;                                                       \
        if (!(cond)) {                                                  \
            failures++;                                                 \
            printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);      \
        }                                                               \
    } while (0)

#define CHECK_EQ(a, b)                                                          \
    do {                                                                        \
        checks++;                                                               \
        auto _a = (a);                                                          \
        auto _b = (b);                                                          \
        if (!(_a == _b)) {                                                      \
            failures++;                                                         \
            std::string sa = toStr(_a), sb = toStr(_b);                         \
            printf("FAIL %s:%d: %s == %s  (got '%s' vs '%s')\n", __FILE__,      \
                   __LINE__, #a, #b, sa.c_str(), sb.c_str());                   \
        }                                                                       \
    } while (0)

static std::string toStr(const std::string &s) { return s; }
static std::string toStr(const char *s) { return s; }
static std::string toStr(long long v) { return std::to_string(v); }
static std::string toStr(unsigned long v) { return std::to_string(v); }
static std::string toStr(int v) { return std::to_string(v); }
static std::string toStr(char c) { return c ? std::string(1, c) : std::string("\\0"); }
static std::string toStr(bool b) { return b ? "true" : "false"; }

using namespace cq;

// ── parser ─────────────────────────────────────────────────────────────────

static void testParseBasic() {
    CsvSettings st;
    st.separator = ',';
    auto rows = st.parse("a,b,c\n1,2,3\n");
    CHECK_EQ(rows.size(), (unsigned long)2);
    CHECK_EQ(rows[0].size(), (unsigned long)3);
    CHECK_EQ(rows[0][0], "a");
    CHECK_EQ(rows[1][2], "3");

    // CRLF + no trailing newline
    rows = st.parse("a,b\r\nc,d");
    CHECK_EQ(rows.size(), (unsigned long)2);
    CHECK_EQ(rows[1][1], "d");

    // empty fields
    rows = st.parse("a,,c\n,,\n");
    CHECK_EQ(rows[0][1], "");
    CHECK_EQ(rows[1].size(), (unsigned long)3);
}

static void testParseQuotes() {
    CsvSettings st;
    st.separator = ',';
    auto rows = st.parse("\"a,b\",c\n\"x\"\"y\",\"multi\nline\"\n");
    CHECK_EQ(rows.size(), (unsigned long)2);
    CHECK_EQ(rows[0][0], "a,b");
    CHECK_EQ(rows[1][0], "x\"y");
    CHECK_EQ(rows[1][1], "multi\nline");

    // quotes disabled → literal
    st.useQuotes = false;
    rows = st.parse("\"a,b\",c\n");
    CHECK_EQ(rows[0].size(), (unsigned long)3);
    CHECK_EQ(rows[0][0], "\"a");

    // trailing whitespace trimmed, but not inside closed quotes
    st.useQuotes = true;
    rows = st.parse("\"padded  \",x  \n");
    CHECK_EQ(rows[0][0], "padded  ");
    CHECK_EQ(rows[0][1], "x");
}

static void testParseComments() {
    CsvSettings st;
    st.separator = ',';
    st.commentChar = '#';
    auto rows = st.parse("# comment line\na,b\n#more\nc,d\n");
    CHECK_EQ(rows.size(), (unsigned long)2);
    CHECK_EQ(rows[0][0], "a");
    CHECK_EQ(rows[1][0], "c");
}

static void testParseFixedWidth() {
    CsvSettings st;
    st.isFixedWidth = true;
    st.fieldWidths = {4, 6, -1};
    auto rows = st.parse("abc def   ghi\n123 45678 9\n");
    CHECK_EQ(rows.size(), (unsigned long)2);
    CHECK_EQ(rows[0][0], "abc");
    CHECK_EQ(rows[0][1], "def");
    CHECK_EQ(rows[0][2], "ghi");
    CHECK_EQ(rows[1][1], "45678");
}

// ── analyzer ───────────────────────────────────────────────────────────────

static void testAnalyzeSeparators() {
    auto s = analyze("a,b,c\n1,2,3\n4,5,6\n");
    CHECK_EQ(s.separator, ',');

    s = analyze("a;b;c\n1;2;3\n4;5;6\n");
    CHECK_EQ(s.separator, ';');

    s = analyze("a\tb\tc\n1\t2\t3\n");
    CHECK_EQ(s.separator, '\t');

    s = analyze("a|b|c\n1|2|3\n");
    CHECK_EQ(s.separator, '|');

    // separator inside quotes: quoted analysis should still find ';'
    s = analyze("name;note\n\"x;y\";n1\n\"a;b\";n2\nplain;n3\n");
    CHECK_EQ(s.separator, ';');

    // no structure at all (NB: varying space counts per line — equal counts
    // would make space a legitimate zero-variance separator, in Windows too)
    s = analyze("hello world\nfoo bar baz qux quux\nx\n");
    CHECK_EQ(s.separator, '\0');
    CHECK(!s.isFixedWidth);
}

static void testAnalyzeW3C() {
    std::string log =
        "#Version: 1.0\n"
        "#Fields: date time cs-method cs-uri\n"
        "2026-01-01 00:00:01 GET /index.html\n"
        "2026-01-01 00:00:02 GET /about.html\n";
    CsvSettings s;
    CHECK(detectW3C(log, &s));
    CHECK_EQ(s.separator, ' ');
    CHECK_EQ(s.fieldNames.size(), (unsigned long)4);
    CHECK_EQ(s.fieldNames[2], "cs-method");
    CHECK_EQ(s.commentChar, '#');
    CHECK_EQ(s.hasHeader, 0);

    // parse the log with those settings — comment lines skipped
    auto rows = s.parse(log);
    CHECK_EQ(rows.size(), (unsigned long)2);
    CHECK_EQ(rows[0][2], "GET");
}

static void testAnalyzeFixedWidth() {
    std::string text =
        "NAME      AGE   CITY      STATE\n"
        "alice     30    berlin    BE\n"
        "bob       41    hamburg   HH\n"
        "carol     28    munich    BY\n";
    auto s = analyze(text);
    CHECK(s.isFixedWidth);
    CHECK(s.fieldWidths.size() >= 4);
    auto rows = s.parse(text);
    CHECK_EQ(rows.size(), (unsigned long)4);
    CHECK_EQ(rows[1][0], "alice");
    CHECK_EQ(rows[2][1], "41");
}

// ── column types ───────────────────────────────────────────────────────────

static void testColumnTypes() {
    CsvSettings st;
    st.separator = ',';
    auto data = st.parse("name,age,score\nalice,30,1.5\nbob,41,2.25\ncarol,28,3\n");
    CsvColumnTypes types(data, st);
    CHECK(types.hasHeader);
    CHECK_EQ(types.columns.size(), (unsigned long)3);
    CHECK_EQ(types.columns[0].name, "name");
    CHECK(types.columns[1].dataType == ColumnType::Integer);
    CHECK(types.columns[2].dataType == ColumnType::Decimal);
    CHECK_EQ(types.columns[1].maxInteger, (long long)41);

    // no header: numbers everywhere → Col1..ColN
    data = st.parse("1,2\n3,4\n5,6\n");
    CsvColumnTypes noHeader(data, st);
    CHECK(!noHeader.hasHeader);
    CHECK_EQ(noHeader.columns[0].name, "Col1");
    CHECK_EQ(noHeader.columns[1].name, "Col2");

    // initial zeros stay strings by default
    data = st.parse("id,code\n1,0014\n2,0015\n3,0016\n");
    CsvColumnTypes zeros(data, st);
    CHECK(zeros.columns[1].dataType == ColumnType::String);

    // MaxIntegerStringLength: 11-digit numbers are strings
    data = st.parse("a\n12345678901\n12345678902\n");
    CsvColumnTypes longNum(data, st);
    CHECK(longNum.columns[0].dataType == ColumnType::String);

    // duplicate headers deduped; unsafe chars stripped, original remembered
    data = st.parse("First Name,First Name,x!y\na,b,c\nd,e,f\n");
    CsvSettings withHeader = st;
    withHeader.hasHeader = 1;
    CsvColumnTypes dup(data, withHeader);
    CHECK_EQ(dup.columns[0].name, "FirstName");
    CHECK_EQ(dup.columns[1].name, "FirstName2");
    CHECK_EQ(dup.columns[2].name, "xy");
    CHECK_EQ(dup.columnUnsafeNames.at("FirstName"), "First Name");

    // comma-decimal detection
    data = st.parse("v\n1;5\n2;25\n");  // not really ; separated — craft directly
    Rows commaRows = {{"v"}, {"1,5"}, {"2,25"}};
    CsvColumnTypes commaDec(commaRows, withHeader);
    CHECK(commaDec.columns[0].dataType == ColumnType::Decimal);
}

static void testTryParseLong() {
    long long v = 0;
    CHECK(tryParseLong("123", &v) && v == 123);
    CHECK(tryParseLong(" -45 ", &v) && v == -45);
    CHECK(tryParseLong("+7", &v) && v == 7);
    CHECK(!tryParseLong("", &v));
    CHECK(!tryParseLong("12a", &v));
    CHECK(!tryParseLong("1.5", &v));
    CHECK(!tryParseLong("99999999999999999999", &v));  // overflow
    CHECK(tryParseLong("9223372036854775807", &v) && v == 9223372036854775807LL);
    CHECK(!tryParseLong("9223372036854775808", &v));
}

// ── storage ────────────────────────────────────────────────────────────────

static void testStorage() {
    SqliteStorage storage(":memory:");
    storage.testConnection();

    CsvSettings st;
    st.separator = ',';
    auto data = st.parse("name,age\nalice,30\nbob,41\n");
    CsvColumnTypes types(data, st);
    std::string table = storage.saveData(1001, data, types, false);
    CHECK_EQ(table, "T1");

    storage.setActiveTab(1001);
    auto result = storage.executeQuery("SELECT * FROM THIS ORDER BY name", true);
    CHECK_EQ(result.size(), (unsigned long)3);  // header + 2 rows
    CHECK_EQ(result[0][0], "name");
    CHECK_EQ(result[1][0], "alice");
    CHECK_EQ(result[2][1], "41");

    // second buffer gets T2; THIS switches
    auto data2 = st.parse("x\n9\n8\n7\n");
    CsvColumnTypes types2(data2, st);
    CHECK_EQ(storage.saveData(1002, data2, types2, false), "T2");
    storage.setActiveTab(1002);
    result = storage.executeQuery("SELECT COUNT(*) FROM THIS", true);
    CHECK_EQ(result[1][0], "3");

    // re-parse of buffer 1001 reuses T1
    CHECK_EQ(storage.saveData(1001, data, types, false), "T1");

    // saveMore appends
    Rows more = {{"carol", "28"}};
    storage.saveMore(1001, more);
    storage.setActiveTab(1001);
    result = storage.executeQuery("SELECT COUNT(*) FROM THIS", true);
    CHECK_EQ(result[1][0], "3");

    // sqlite_master lists tables + view
    result = storage.executeQuery("SELECT * FROM sqlite_master", true);
    CHECK(result.size() > 3);

    // limited select text
    CHECK_EQ(storage.createLimitedSelect(10000), "SELECT * FROM THIS LIMIT 10000");

    // bad SQL throws with a message
    bool threw = false;
    try {
        storage.executeQuery("SELECT * FROM nonexistent", true);
    } catch (const StorageError &e) {
        threw = true;
        CHECK(std::string(e.what()).find("nonexistent") != std::string::npos);
    }
    CHECK(threw);

    // detected column types → typed schema still queryable
    storage.saveData(1003, data, types, true);
    storage.setActiveTab(1003);
    result = storage.executeQuery("SELECT age FROM THIS WHERE age > 35", true);
    CHECK_EQ(result.size(), (unsigned long)2);
    CHECK_EQ(result[1][0], "41");

    // unsafe column maps
    Rows spacey = {{"First Name"}, {"a"}, {"b"}};
    CsvSettings withHeader = st;
    withHeader.hasHeader = 1;
    CsvColumnTypes spaceTypes(spacey, withHeader);
    storage.saveData(1004, spacey, spaceTypes, false);
    const auto *maps = storage.unsafeColumnMaps(1004);
    CHECK(maps && maps->at("FirstName") == "First Name");
}

// ── generation ─────────────────────────────────────────────────────────────

static void testGenerate() {
    CsvSettings st;
    st.separator = ',';
    st.hasHeader = 1;
    Rows rows = {{"plain", "with,comma", "with\"quote"}, {" lead", "trail ", "ok"}};
    std::string out = st.generate({"a", "b", "c"}, rows, nullptr, "\n");
    CHECK_EQ(out,
             "a,b,c\n"
             "plain,\"with,comma\",\"with\"\"quote\"\n"
             "\" lead\",\"trail \",ok\n");

    // no header
    st.hasHeader = 0;
    out = st.generate({"a", "b", "c"}, {{"1", "2", "3"}}, nullptr, "\n");
    CHECK_EQ(out, "1,2,3\n");

    // header alias
    st.hasHeader = 1;
    std::map<std::string, std::string> alias = {{"a", "First Name"}};
    out = st.generate({"a", "b"}, {}, &alias, "\n");
    CHECK_EQ(out, "First Name,b\n");

    // round-trip: generate → parse
    st.hasHeader = 1;
    out = st.generate({"a", "b"}, {{"x,y", "line\nbreak"}}, nullptr, "\n");
    auto parsed = st.parse(out);
    CHECK_EQ(parsed.size(), (unsigned long)2);
    CHECK_EQ(parsed[1][0], "x,y");
    CHECK_EQ(parsed[1][1], "line\nbreak");
}

int main() {
    testParseBasic();
    testParseQuotes();
    testParseComments();
    testParseFixedWidth();
    testAnalyzeSeparators();
    testAnalyzeW3C();
    testAnalyzeFixedWidth();
    testColumnTypes();
    testTryParseLong();
    testStorage();
    testGenerate();

    printf("%d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
