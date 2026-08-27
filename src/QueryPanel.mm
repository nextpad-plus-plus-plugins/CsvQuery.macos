// CsvQuery.macos — QueryPanel.mm: the docked CSV Query window.
// Port of Forms/QueryWindow.cs. The Windows plugin ran parsing/queries on a
// background Task; this port runs them synchronously on the main thread with
// the same busy-guard + disabled-controls behavior (the host marshals plugin
// messages to the main thread anyway, and Scintilla isn't thread-safe here).

#import "QueryPanel.h"

#import "CqDialogs.h"
#import "CqSettings.h"
#include "Scintilla.h"
#include "XmlSettingsMac.h"
#include "engine/SqliteStorage.h"

#include <chrono>
#include <fstream>
#include <memory>
#include <sstream>

static NppData *gNpp = nullptr;

static intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return gNpp->_sendMessage(gNpp->_nppHandle, msg, w, l);
}
static NppHandle curSci() {
    int which = -1;
    npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    return which == 0 ? gNpp->_scintillaMainHandle : gNpp->_scintillaSecondHandle;
}
static intptr_t sci(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return gNpp->_sendMessage(curSci(), msg, w, l);
}

static std::string sciTextRange(intptr_t start, intptr_t end) {
    if (end <= start) return "";
    // +1 for the NUL Scintilla appends; the string keeps the exact range
    // (documents containing NUL bytes must not be truncated).
    std::string text((size_t)(end - start) + 1, '\0');
    Sci_TextRangeFull tr = {{(Sci_Position)start, (Sci_Position)end}, &text[0]};
    sci(SCI_GETTEXTRANGEFULL, 0, (intptr_t)&tr);
    text.resize((size_t)(end - start));
    return text;
}

static NSString *ns(const std::string &s) {
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

// ── the table view (adds ⌘C copy on top of the context menu) ───────────────

@interface CqTableView : NSTableView
@end

@class CqQueryPanelController;
static CqQueryPanelController *sController = nil;

// ── panel controller ────────────────────────────────────────────────────────

@interface CqQueryPanelController
    : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSComboBoxDelegate,
                NSControlTextEditingDelegate> {
  @public
    std::unique_ptr<cq::SqliteStorage> storage;

    // grid model (first row of executeQuery results = column names)
    std::vector<std::string> gridColumns;   // sanitized display names
    cq::Rows gridRows;
    bool hasGrid;
    uintptr_t gridBufferId;

    // _lastRunQuery
    bool haveLastRun;
    uintptr_t lastRunBufferId;
    std::string lastRunQuery;

    // Main._lastSeparator (per-buffer remembered manual separator lives in
    // PluginEntry; the panel remembers generate settings)
    bool haveLastGenerate;
    cq::CsvSettings lastGenerateSettings;

    bool busy;
}
@property(nonatomic, strong) NSView *view;
@property(nonatomic, strong) NSComboBox *queryBox;
@property(nonatomic, strong) NSButton *execButton;
@property(nonatomic, strong) NSButton *readButton;
@property(nonatomic, strong) CqTableView *tableView;
@property(nonatomic, strong) NSScrollView *scrollView;
@property(nonatomic, strong) NSMenuItem *rowNumbersItem;
@property(nonatomic) BOOL showRowNumbers;
@property(nonatomic) BOOL styled;
@property(nonatomic, strong) NSColor *styleFore;
@property(nonatomic, strong) NSColor *styleBack;
@property(nonatomic, strong) NSColor *styleInBetween;
- (void)executeForBuffer:(uintptr_t)bufferId;
- (void)copySelectedRowsIncludingHeaders:(BOOL)withHeaders;
@end

@implementation CqTableView
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) ==
            NSEventModifierFlagCommand &&
        [event.charactersIgnoringModifiers isEqualToString:@"c"]) {
        [sController copySelectedRowsIncludingHeaders:NO];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation CqQueryPanelController

// ── construction ────────────────────────────────────────────────────────────

- (instancetype)init {
    if ((self = [super init])) {
        hasGrid = false;
        gridBufferId = 0;
        haveLastRun = false;
        lastRunBufferId = 0;
        haveLastGenerate = false;
        busy = false;
        [self buildView];
        [self loadQueryCache];
        if (cqSettings().useNppStyling) [self applyStyling:YES];
    }
    return self;
}

- (void)buildView {
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 640, 400)];
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    const CGFloat topH = 26, pad = 6;
    CGFloat y = v.frame.size.height - topH - pad;

    // Read File (rightmost), Execute, then the query box fills the rest —
    // same order as the Windows QueryWindow (txbQuery | btnExec | btnAnalyze).
    NSButton *readBtn = [NSButton buttonWithTitle:@"Read File"
                                           target:self
                                           action:@selector(onReadFile:)];
    readBtn.bezelStyle = NSBezelStyleRounded;
    readBtn.frame = NSMakeRect(v.frame.size.width - 92, y - 2, 86, topH + 2);
    readBtn.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [v addSubview:readBtn];
    self.readButton = readBtn;

    NSButton *execBtn = [NSButton buttonWithTitle:@"Execute"
                                           target:self
                                           action:@selector(onExecute:)];
    execBtn.bezelStyle = NSBezelStyleRounded;
    execBtn.frame = NSMakeRect(v.frame.size.width - 92 - 84, y - 2, 80, topH + 2);
    execBtn.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    [v addSubview:execBtn];
    self.execButton = execBtn;

    NSComboBox *query = [[NSComboBox alloc]
        initWithFrame:NSMakeRect(pad, y, v.frame.size.width - 92 - 84 - pad * 2, topH)];
    query.usesDataSource = NO;
    query.completes = YES;  // txbQuery.AutoCompleteCustomSource
    query.delegate = self;
    query.font = [NSFont userFixedPitchFontOfSize:12];
    query.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    [v addSubview:query];
    self.queryBox = query;

    CqTableView *table = [[CqTableView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
    table.dataSource = self;
    table.delegate = self;
    table.allowsMultipleSelection = YES;
    table.allowsColumnReordering = NO;
    table.usesAlternatingRowBackgroundColors = YES;
    if (@available(macOS 11.0, *)) table.style = NSTableViewStylePlain;
    table.columnAutoresizingStyle = NSTableViewNoColumnAutoresizing;
    self.tableView = table;

    // Context menu — 1:1 with the Windows grid's ContextMenuStrip
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    [menu addItemWithTitle:@"Copy" action:@selector(onCopy:) keyEquivalent:@""]
        .target = self;
    [menu addItemWithTitle:@"Copy with headers"
                    action:@selector(onCopyWithHeaders:)
             keyEquivalent:@""]
        .target = self;
    [menu addItemWithTitle:@"Select All" action:@selector(onSelectAll:) keyEquivalent:@""]
        .target = self;
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Create new CSV..."
                    action:@selector(onCreateNewCsv:)
             keyEquivalent:@""]
        .target = self;
    NSMenuItem *rowNumbers = [menu addItemWithTitle:@"Show row numbers"
                                             action:@selector(onToggleRowNumbers:)
                                      keyEquivalent:@""];
    rowNumbers.target = self;
    self.rowNumbersItem = rowNumbers;
    table.menu = menu;

    NSScrollView *scroll = [[NSScrollView alloc]
        initWithFrame:NSMakeRect(pad, pad, v.frame.size.width - pad * 2,
                                 y - pad * 2)];
    scroll.documentView = table;
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.borderType = NSBezelBorder;
    [v addSubview:scroll];
    self.scrollView = scroll;

    self.view = v;
}

// ── query cache (PluginStorage.QueryCachePath) ─────────────────────────────

- (std::string)queryCachePath {
    return cqStoragePath("querycache.txt");
}

- (void)loadQueryCache {
    if (!cqSettings().saveQueryCache) return;
    std::string path = [self queryCachePath];
    if (path.empty()) return;
    std::ifstream in(path);
    if (!in) return;
    std::vector<std::string> lines;
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (!line.empty()) lines.push_back(line);
    }
    in.close();
    // Arbitrary limit of 1000 cached queries; reduce to 900 to avoid a
    // rewrite every time.
    if (lines.size() > 1000) {
        lines.erase(lines.begin(), lines.end() - 900);
        std::ofstream out(path, std::ios::trunc);
        for (const auto &l : lines) out << l << "\n";
    }
    for (const auto &l : lines) [self.queryBox addItemWithObjectValue:ns(l)];
}

- (void)rememberQuery:(const std::string &)query {
    NSString *q = ns(query);
    if ([self.queryBox indexOfItemWithObjectValue:q] != NSNotFound) return;
    [self.queryBox addItemWithObjectValue:q];
    if (cqSettings().saveQueryCache) {
        std::string path = [self queryCachePath];
        if (!path.empty()) {
            std::ofstream out(path, std::ios::app);
            if (out) out << query << "\n";
        }
    }
}

// ── helpers ────────────────────────────────────────────────────────────────

- (void)message:(NSString *)text {
    NSAlert *a = [NSAlert new];
    a.messageText = @"CSV Query Error";  // Resources.Title_CSV_Query_Error
    a.informativeText = text;
    [a runModal];
}

- (void)uiEnabled:(BOOL)enabled {
    self.queryBox.enabled = enabled;
    self.execButton.enabled = enabled;
    self.readButton.enabled = enabled;
}

// QueryWindow.StartSomething — busy guard + disabled UI around an action.
- (void)startSomething:(void (^)(void))action {
    if (busy) {
        [self message:@"CSV Query is busy"];
        return;
    }
    busy = true;
    [self uiEnabled:NO];
    @try {
        action();
    } @finally {
        busy = false;
        [self uiEnabled:YES];
    }
}

// ── parse pipeline ─────────────────────────────────────────────────────────

// The analyze part of QueryWindow.Analyze: W3C → XML (if enabled) → frequency.
static cq::CsvSettings analyzeText(const std::string &text) {
    cq::CsvSettings settings;
    if (cq::detectW3C(text, &settings)) return settings;
    if (cqSettings().parseXmlFiles && cq::xmlTryAnalyze(text, &settings))
        return settings;
    return cq::analyzeFrequency(text);
}

- (void)analyzeSilent:(bool)silent {
    uintptr_t bufferId = (uintptr_t)npp(NPPM_GETCURRENTBUFFERID);
    intptr_t textLength = sci(SCI_GETLENGTH);
    std::string sample = sciTextRange(0, std::min<intptr_t>(100000, textLength));

    cq::CsvSettings csvSettings = analyzeText(sample);
    if (csvSettings.separator == '\0' && !csvSettings.isFixedWidth &&
        csvSettings.xmlLineElement.empty()) {
        if (silent) return;
        CqParseDialogConfig config = {};
        if (!cqRunParseSettingsDialog(config, &csvSettings)) return;
    }

    std::string text = sciTextRange(0, textLength);
    [self parseWithSettings:csvSettings text:text bufferId:bufferId];
}

// QueryWindow.Parse — parse + save to DB in 10000-row chunks + pick query.
- (void)parseWithSettings:(const cq::CsvSettings &)csvSettings
                     text:(const std::string &)text
                 bufferId:(uintptr_t)bufferId {
    if (!storage) {
        [self message:@"No data storage available"];
        return;
    }

    cq::Rows data;
    @try {
        if (!csvSettings.xmlLineElement.empty())
            data = cq::xmlParse(csvSettings, text);
        else
            data = csvSettings.parse(text);
    } @catch (NSException *e) {
        [self message:[NSString stringWithFormat:@"Error when parsing text:\n%@",
                                                 e.reason]];
        return;
    }
    if (data.empty()) {
        [self message:@"Error when parsing text:\nNo data found"];
        return;
    }

    const size_t chunkSize = 10000;  // DataSettings.ChunkSize
    long long count = 0;
    try {
        size_t firstChunkLen = std::min(chunkSize, data.size());
        cq::Rows firstChunk(data.begin(), data.begin() + firstChunkLen);
        cq::CsvColumnTypes columnTypes(firstChunk, csvSettings);
        storage->saveData(bufferId, firstChunk, columnTypes,
                          cqSettings().detectDbColumnTypes);
        for (size_t at = firstChunkLen; at < data.size(); at += chunkSize) {
            count += chunkSize;  // Windows counted a full chunk per iteration
            size_t len = std::min(chunkSize, data.size() - at);
            cq::Rows chunk(data.begin() + at, data.begin() + at + len);
            storage->saveMore(bufferId, chunk);
        }
    } catch (const std::exception &e) {
        [self message:[NSString
                          stringWithFormat:@"Error when saving data to database:\n%s",
                                           e.what()]];
        return;
    }

    // If this is a refresh (same file as before) keep the existing query,
    // otherwise reset to a plain SELECT.
    std::string queryText = self.queryBox.stringValue.UTF8String ?: "";
    bool queryIsBlank = true;
    for (char c : queryText)
        if (!isspace((unsigned char)c)) { queryIsBlank = false; break; }

    if (!hasGrid || gridBufferId != bufferId || queryIsBlank || !haveLastRun ||
        lastRunBufferId != gridBufferId) {
        std::string selectQuery = "SELECT * FROM THIS";
        if (count > 10000) selectQuery = storage->createLimitedSelect(10000);
        self.queryBox.stringValue = ns(selectQuery);
    } else if (lastRunBufferId == gridBufferId && haveLastRun) {
        self.queryBox.stringValue = ns(lastRunQuery);
    }

    [self executeForBuffer:bufferId];
}

// ── execute (QueryWindow.Execute) ──────────────────────────────────────────

- (void)executeForBuffer:(uintptr_t)bufferId {
    if (!storage) {
        [self message:@"No data storage available"];
        return;
    }
    auto t0 = std::chrono::steady_clock::now();

    storage->setActiveTab(bufferId);

    std::string query = self.queryBox.stringValue.UTF8String ?: "";
    cq::Rows toshow;
    try {
        toshow = storage->executeQuery(query, true);
    } catch (const cq::StorageError &e) {
        [self message:[NSString stringWithFormat:@"Could not execute query:\n%s",
                                                 e.what()]];
        return;
    } catch (...) {
        [self message:@"Could not execute query"];
        return;
    }

    if (toshow.empty()) {
        [self message:@"Query returned no data"];
        return;
    }

    // Column names: strip commas, dedupe (safePrefix + counter, with a "_"
    // separator when the name already ends in a digit) — QueryWindow.Execute.
    std::vector<std::string> columns;
    for (const auto &raw : toshow[0]) {
        std::string safeName;
        for (char c : raw)
            if (c != ',') safeName += c;
        if (std::find(columns.begin(), columns.end(), safeName) != columns.end()) {
            std::string safePrefix = safeName;
            if (!safePrefix.empty() && safePrefix.back() >= '0' && safePrefix.back() <= '9')
                safePrefix += "_";
            int c = 2;
            do
                safeName = safePrefix + std::to_string(c++);
            while (std::find(columns.begin(), columns.end(), safeName) != columns.end());
        }
        columns.push_back(safeName);
    }

    gridColumns = std::move(columns);
    gridRows.assign(toshow.begin() + 1, toshow.end());
    hasGrid = true;
    gridBufferId = bufferId;
    [self rebuildTableColumns];
    [self.tableView reloadData];
    [self autosizeColumns];

    // Store query in history
    haveLastRun = true;
    lastRunBufferId = bufferId;
    lastRunQuery = query;
    [self rememberQuery:query];

    if (cqSettings().debugMode) {
        auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                      std::chrono::steady_clock::now() - t0).count();
        [self message:[NSString stringWithFormat:@"Query executed in %lld ms, %zu rows",
                                                 (long long)ms, gridRows.size()]];
    }
}

// ── table plumbing ─────────────────────────────────────────────────────────

- (void)rebuildTableColumns {
    NSTableView *table = self.tableView;
    while (table.tableColumns.count > 0)
        [table removeTableColumn:table.tableColumns.lastObject];

    if (self.showRowNumbers) {
        NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"#"];
        col.title = @"#";
        col.width = 44;
        [table addTableColumn:col];
    }
    for (size_t i = 0; i < gridColumns.size(); i++) {
        NSTableColumn *col = [[NSTableColumn alloc]
            initWithIdentifier:[NSString stringWithFormat:@"c%zu", i]];
        col.title = ns(gridColumns[i]);
        col.minWidth = 30;
        [table addTableColumn:col];
    }
}

// AutoResizeColumns(DisplayedCells) equivalent: size to header + a sample of
// the first rows.
- (void)autosizeColumns {
    NSTableView *table = self.tableView;
    NSDictionary *attrs = @{NSFontAttributeName : [NSFont systemFontOfSize:12]};
    size_t sample = std::min<size_t>(gridRows.size(), 100);
    NSUInteger ci = 0;
    for (NSTableColumn *col in table.tableColumns) {
        if ([col.identifier isEqualToString:@"#"]) { ci++; continue; }
        size_t dataIndex = (size_t)[col.identifier substringFromIndex:1].integerValue;
        CGFloat w = [col.title sizeWithAttributes:attrs].width + 24;
        for (size_t r = 0; r < sample; r++) {
            if (dataIndex >= gridRows[r].size()) continue;
            CGFloat cw = [ns(gridRows[r][dataIndex]) sizeWithAttributes:attrs].width + 16;
            if (cw > w) w = cw;
        }
        col.width = std::min<CGFloat>(w, 400);
        ci++;
    }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)gridRows.size();
}

- (NSView *)tableView:(NSTableView *)tableView
    viewForTableColumn:(NSTableColumn *)tableColumn
                   row:(NSInteger)row {
    NSString *identifier = tableColumn.identifier;
    NSTableCellView *cell = [tableView makeViewWithIdentifier:identifier owner:self];
    NSTextField *text;
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 100, 18)];
        cell.identifier = identifier;
        text = [NSTextField labelWithString:@""];
        text.frame = NSMakeRect(2, 0, 96, 18);
        text.autoresizingMask = NSViewWidthSizable;
        text.font = [NSFont systemFontOfSize:12];
        text.lineBreakMode = NSLineBreakByTruncatingTail;
        [cell addSubview:text];
        cell.textField = text;
    } else
        text = cell.textField;

    if ([identifier isEqualToString:@"#"]) {
        text.stringValue = [NSString stringWithFormat:@"%ld", (long)(row + 1)];
        text.textColor = [NSColor secondaryLabelColor];
        text.alignment = NSTextAlignmentRight;
    } else {
        size_t dataIndex = (size_t)[identifier substringFromIndex:1].integerValue;
        const auto &r = gridRows[(size_t)row];
        text.stringValue = dataIndex < r.size() ? ns(r[dataIndex]) : @"";
        text.textColor = self.styled ? self.styleFore : [NSColor labelColor];
        text.alignment = NSTextAlignmentLeft;
    }
    return cell;
}

// ── actions ────────────────────────────────────────────────────────────────

- (void)onReadFile:(id)sender {
    [self startSomething:^{ [self analyzeSilent:false]; }];
}

- (void)onExecute:(id)sender {
    [self startSomething:^{
        uintptr_t bufferId = (uintptr_t)npp(NPPM_GETCURRENTBUFFERID);
        [self executeForBuffer:bufferId];
    }];
}

// Enter in the query box executes (OnQueryTextboxKeyDown).
- (BOOL)control:(NSControl *)control
               textView:(NSTextView *)textView
    doCommandBySelector:(SEL)commandSelector {
    if (control == self.queryBox && commandSelector == @selector(insertNewline:)) {
        [self onExecute:nil];
        return YES;
    }
    return NO;
}

- (void)onCopy:(id)sender {
    [self copySelectedRowsIncludingHeaders:NO];
}

- (void)onCopyWithHeaders:(id)sender {
    [self copySelectedRowsIncludingHeaders:YES];
}

- (void)onSelectAll:(id)sender {
    [self.tableView selectAll:nil];
}

- (void)copySelectedRowsIncludingHeaders:(BOOL)withHeaders {
    NSIndexSet *selection = self.tableView.selectedRowIndexes;
    if (selection.count == 0) return;
    std::ostringstream out;
    if (withHeaders) {
        for (size_t i = 0; i < gridColumns.size(); i++) {
            if (i) out << "\t";
            out << gridColumns[i];
        }
        out << "\n";
    }
    for (NSUInteger idx = selection.firstIndex; idx != NSNotFound;
         idx = [selection indexGreaterThanIndex:idx]) {
        if (idx >= gridRows.size()) break;
        const auto &row = gridRows[idx];
        for (size_t i = 0; i < row.size(); i++) {
            if (i) out << "\t";
            out << row[i];
        }
        out << "\n";
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:ns(out.str()) forType:NSPasteboardTypeString];
}

- (void)onToggleRowNumbers:(id)sender {
    self.showRowNumbers = !self.showRowNumbers;
    self.rowNumbersItem.state =
        self.showRowNumbers ? NSControlStateValueOn : NSControlStateValueOff;
    [self rebuildTableColumns];
    [self.tableView reloadData];
    [self autosizeColumns];
}

// OnMenuClickCreateNewCSV
- (void)onCreateNewCsv:(id)sender {
    if (!hasGrid) {
        [self message:@"No results available to convert"];
        return;
    }

    cq::CsvSettings settings;
    if (haveLastGenerate)
        settings = lastGenerateSettings;
    else {
        settings.separator = cqUnescapeSeparator(cqSettings().defaultSeparator);
        settings.useQuotes = true;
        settings.commentChar = '\0';
        settings.hasHeader = 1;
    }

    CqParseDialogConfig config = {};
    config.mainLabel = @"How should the CSV be generated?";
    config.okTitle = @"Ok";
    config.hideCommentChar = YES;
    config.headerTwoState = YES;
    config.headerTitle = @"Create header row";
    if (!cqRunParseSettingsDialog(config, &settings)) return;

    // Generate up front (the alias map lives on the storage, keyed by the
    // grid's buffer). The Windows StreamWriter always wrote CRLF; the port
    // writes LF here and lets the ADDTEXT below target the new document,
    // whose EOL mode is queried at insert time.
    const std::map<std::string, std::string> *headerAlias = nullptr;
    if (cqSettings().useOriginalColumnHeadersOnGeneratedCsv && storage)
        headerAlias = storage->unsafeColumnMaps(gridBufferId);

    // Create new tab for results. The host queues IDM_FILE_NEW menu commands
    // asynchronously on the main queue, so the insertion must be deferred one
    // runloop turn — inserting synchronously here would land in the CURRENT
    // document, not the new tab.
    npp(NPPM_MENUCOMMAND, 0, 41001 /* IDM_FILE_NEW */);

    cq::CsvSettings genSettings = settings;
    std::vector<std::string> columns = gridColumns;
    cq::Rows rows = gridRows;
    std::map<std::string, std::string> alias;
    if (headerAlias) alias = *headerAlias;
    bool useAlias = headerAlias != nullptr;
    dispatch_async(dispatch_get_main_queue(), ^{
        // Match the new document's EOL mode (Windows always wrote CRLF).
        std::string eol;
        switch (sci(SCI_GETEOLMODE)) {
            case SC_EOL_CR: eol = "\r"; break;
            case SC_EOL_LF: eol = "\n"; break;
            default:        eol = "\r\n"; break;
        }
        std::string text =
            genSettings.generate(columns, rows, useAlias ? &alias : nullptr, eol);
        sci(SCI_ADDTEXT, text.size(), (intptr_t)text.c_str());
    });

    haveLastGenerate = true;
    lastGenerateSettings = settings;
}

// ── styling (QueryWindow.ApplyStyling / UseNppStyling) ─────────────────────

- (void)applyStyling:(BOOL)active {
    if (active) {
        // Windows asked the host (NPPM_GETEDITORDEFAULT*COLOR); this host
        // doesn't implement those, but they are just STYLE_DEFAULT's colors,
        // which Scintilla answers directly — no host change needed.
        long fg = (long)sci(SCI_STYLEGETFORE, STYLE_DEFAULT);
        long bg = (long)sci(SCI_STYLEGETBACK, STYLE_DEFAULT);
        auto color = [](long colorref) {  // COLORREF is 0x00BBGGRR
            return [NSColor colorWithSRGBRed:((colorref)&0xFF) / 255.0
                                       green:((colorref >> 8) & 0xFF) / 255.0
                                        blue:((colorref >> 16) & 0xFF) / 255.0
                                       alpha:1.0];
        };
        NSColor *fore = color(fg), *back = color(bg);
        // inBetween = (fore + back*3) / 4, per channel
        auto mix = [](CGFloat f, CGFloat b) { return (f + b * 3) / 4; };
        NSColor *f = [fore colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        NSColor *b = [back colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        NSColor *inBetween = [NSColor colorWithSRGBRed:mix(f.redComponent, b.redComponent)
                                                 green:mix(f.greenComponent, b.greenComponent)
                                                  blue:mix(f.blueComponent, b.blueComponent)
                                                 alpha:1.0];
        self.styled = YES;
        self.styleFore = fore;
        self.styleBack = back;
        self.styleInBetween = inBetween;
        self.view.wantsLayer = YES;
        self.view.layer.backgroundColor = back.CGColor;
        self.tableView.backgroundColor = back;
        self.tableView.usesAlternatingRowBackgroundColors = NO;
        self.scrollView.backgroundColor = inBetween;
        self.queryBox.backgroundColor = back;
        self.queryBox.textColor = fore;
    } else {
        self.styled = NO;
        if (self.view.layer) self.view.layer.backgroundColor = nil;
        self.tableView.backgroundColor = [NSColor controlBackgroundColor];
        self.tableView.usesAlternatingRowBackgroundColors = YES;
        self.scrollView.backgroundColor = [NSColor controlBackgroundColor];
        self.queryBox.backgroundColor = [NSColor textBackgroundColor];
        self.queryBox.textColor = [NSColor labelColor];
    }
    [self.tableView reloadData];
}

@end

// ── C interface ─────────────────────────────────────────────────────────────

void cqPanelInit(NppData *nppDataPtr) { gNpp = nppDataPtr; }

static CqQueryPanelController *controller() {
    if (!sController) {
        sController = [CqQueryPanelController new];
        cqPanelRecreateStorage();
    }
    return sController;
}

NSView *cqPanelView(void) {
    return controller().view;
}

void cqPanelStartAnalysis(bool silent) {
    CqQueryPanelController *c = controller();
    [c startSomething:^{ [c analyzeSilent:silent]; }];
}

void cqPanelStartParse(const cq::CsvSettings &settings) {
    CqQueryPanelController *c = controller();
    cq::CsvSettings copy = settings;
    [c startSomething:^{
        uintptr_t bufferId = (uintptr_t)npp(NPPM_GETCURRENTBUFFERID);
        intptr_t textLength = sci(SCI_GETLENGTH);
        std::string text = sciTextRange(0, textLength);
        [c parseWithSettings:copy text:text bufferId:bufferId];
    }];
}

void cqPanelExecuteQuery(NSString *query) {
    CqQueryPanelController *c = controller();
    c.queryBox.stringValue = query ?: @"";
    [c startSomething:^{
        uintptr_t bufferId = (uintptr_t)npp(NPPM_GETCURRENTBUFFERID);
        [c executeForBuffer:bufferId];
    }];
}

void cqPanelApplyStyling(bool active) {
    if (sController) [sController applyStyling:active];
}

void cqPanelRecreateStorage(void) {
    if (!sController) return;
    const std::string &database = cqSettings().database;
    try {
        sController->storage = std::make_unique<cq::SqliteStorage>(database);
    } catch (const std::exception &e) {
        // Main.CreateDataStorage: fall back to in-memory SQLite
        NSAlert *a = [NSAlert new];
        a.messageText = @"CSV Query Error";
        a.informativeText = [NSString
            stringWithFormat:@"Error configuring the SQLite database '%s': %s\n"
                             @"Falling back to in-memory SQLite",
                             database.c_str(), e.what()];
        [a runModal];
        sController->storage = std::make_unique<cq::SqliteStorage>(":memory:");
    }
}

char cqPanelGuessSeparator(void) {
    if (!gNpp) return '\0';
    intptr_t textLength = sci(SCI_GETLENGTH);
    std::string text = sciTextRange(0, std::min<intptr_t>(10000, textLength));
    cq::CsvSettings guessed = analyzeText(text);
    return guessed.separator;
}

void cqPanelShutdown(void) {
    if (sController) sController->storage.reset();
    sController = nil;
}
