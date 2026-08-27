// CsvQuery.macos — CqDialogs.mm: ParseSettings dialog, Settings dialog,
// About box. Modal-dialog scaffolding follows the CSVLint.macos port.

#import "CqDialogs.h"

#import "CqSettings.h"

#define CQ_VERSION "1.0.0"

// ── shared modal-dialog scaffolding ─────────────────────────────────────────

@interface CqDlgController : NSObject
@end
@implementation CqDlgController
- (void)ok:(id)sender     { [NSApp stopModalWithCode:NSModalResponseOK]; }
- (void)cancel:(id)sender { [NSApp stopModalWithCode:NSModalResponseCancel]; }
@end

static NSWindow *makeDialog(NSString *title, CGFloat w, CGFloat h) {
    NSWindow *win = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, w, h)
                  styleMask:NSWindowStyleMaskTitled
                    backing:NSBackingStoreBuffered
                      defer:NO];
    win.title = title;
    win.releasedWhenClosed = NO;
    return win;
}

static NSTextField *addLabel(NSView *v, NSString *text, CGFloat x, CGFloat y, CGFloat w) {
    NSTextField *l = [NSTextField labelWithString:text];
    l.frame = NSMakeRect(x, y, w, 18);
    l.font = [NSFont systemFontOfSize:12];
    [v addSubview:l];
    return l;
}

static NSTextField *addWrappedLabel(NSView *v, NSString *text,
                                    CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    NSTextField *l = [NSTextField wrappingLabelWithString:text];
    l.frame = NSMakeRect(x, y, w, h);
    l.font = [NSFont systemFontOfSize:12];
    [v addSubview:l];
    return l;
}

static NSTextField *addField(NSView *v, NSString *value, CGFloat x, CGFloat y, CGFloat w) {
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(x, y, w, 22)];
    f.stringValue = value ?: @"";
    f.font = [NSFont systemFontOfSize:12];
    [v addSubview:f];
    return f;
}

static NSButton *addCheck(NSView *v, NSString *title, bool on,
                          CGFloat x, CGFloat y, CGFloat w) {
    NSButton *c = [NSButton checkboxWithTitle:title target:nil action:nil];
    c.frame = NSMakeRect(x, y, w, 20);
    c.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    [v addSubview:c];
    return c;
}

static bool runDialog(NSWindow *win, CqDlgController *ctl,
                      NSString *okTitle, NSString *cancelTitle) {
    NSView *v = win.contentView;
    NSButton *cancel = [NSButton buttonWithTitle:(cancelTitle ?: @"Cancel")
                                          target:ctl
                                          action:@selector(cancel:)];
    cancel.frame = NSMakeRect(v.frame.size.width - 100, 10, 90, 28);
    cancel.keyEquivalent = @"\033";
    [v addSubview:cancel];
    NSButton *ok = [NSButton buttonWithTitle:(okTitle ?: @"OK")
                                      target:ctl
                                      action:@selector(ok:)];
    ok.frame = NSMakeRect(v.frame.size.width - 200, 10, 95, 28);
    ok.keyEquivalent = @"\r";
    [v addSubview:ok];

    [win center];
    [win makeKeyAndOrderFront:nil];
    NSModalResponse r = [NSApp runModalForWindow:win];
    [win orderOut:nil];
    return r == NSModalResponseOK;
}

// ── ParseSettings (Forms/ParseSettings.cs) ─────────────────────────────────

BOOL cqRunParseSettingsDialog(const CqParseDialogConfig &config,
                              cq::CsvSettings *settings) {
    CqDlgController *ctl = [CqDlgController new];
    const CGFloat W = 300;
    BOOL showComment = !config.hideCommentChar;
    const CGFloat H = showComment ? 268 : 240;
    NSWindow *win = makeDialog(@"Parse Settings", W, H);
    NSView *v = win.contentView;

    NSString *mainText = config.mainLabel
        ?: @"CSV settings could not be determined automatically.\n\n"
           @"Please enter settings and try again";
    CGFloat y = H - 70;
    addWrappedLabel(v, mainText, 14, y, W - 28, 56);

    y -= 34;
    NSString *sepInitial = @"";
    if (settings->separator == '\t') sepInitial = @"\\t";
    else if (settings->separator != '\0')
        sepInitial = [NSString stringWithFormat:@"%c", settings->separator];
    NSTextField *sepField = addField(v, sepInitial, 14, y, 48);
    addLabel(v, @"Separator", 70, y + 2, W - 84);

    NSTextField *commentField = nil;
    if (showComment) {
        y -= 30;
        NSString *commentInitial = settings->commentChar
            ? [NSString stringWithFormat:@"%c", settings->commentChar] : @"";
        commentField = addField(v, commentInitial, 14, y, 48);
        addLabel(v, @"Comment lines start with", 70, y + 2, W - 84);
    }

    y -= 28;
    NSButton *quotesCheck =
        addCheck(v, @"Text might be surrounded by quotes", settings->useQuotes,
                 14, y, W - 28);

    y -= 24;
    NSButton *headerCheck = addCheck(
        v, config.headerTitle ?: @"First row is headers (yes/no/unknown)",
        false, 14, y, W - 28);
    if (config.headerTwoState) {
        headerCheck.state = settings->hasHeader == 1 ? NSControlStateValueOn
                                                     : NSControlStateValueOff;
    } else {
        headerCheck.allowsMixedState = YES;
        headerCheck.state = settings->hasHeader < 0 ? NSControlStateValueMixed
                            : settings->hasHeader == 1 ? NSControlStateValueOn
                                                       : NSControlStateValueOff;
    }

    y -= 24;
    NSButton *fixedWidthCheck =
        addCheck(v, @"Is fixed-width file", settings->isFixedWidth, 14, y, W - 28);

    if (!runDialog(win, ctl, config.okTitle ?: @"Try again", @"Cancel"))
        return NO;

    // ParseSettings.Settings property
    cq::CsvSettings out;
    out.separator = cqUnescapeSeparator(sepField.stringValue.UTF8String ?: "");
    out.useQuotes = quotesCheck.state == NSControlStateValueOn;
    if (commentField) {
        NSString *c = commentField.stringValue;
        out.commentChar = c.length ? (char)[c UTF8String][0] : '\0';
    }
    out.hasHeader = headerCheck.state == NSControlStateValueMixed ? -1
                    : headerCheck.state == NSControlStateValueOn  ? 1
                                                                  : 0;
    out.isFixedWidth = fixedWidthCheck.state == NSControlStateValueOn;
    *settings = out;
    return YES;
}

// ── Settings dialog (SettingsBase.ShowDialog / PropertyGrid) ───────────────

BOOL cqRunSettingsDialog(CqSettingsValidator validateDatabase) {
    CqSettings &live = cqSettings();
    CqDlgController *ctl = [CqDlgController new];
    const CGFloat W = 420, H = 520;
    NSWindow *win = makeDialog(@"Settings", W, H);
    NSView *v = win.contentView;

    auto ns = [](const std::string &s) {
        return [NSString stringWithUTF8String:s.c_str()] ?: @"";
    };
    auto groupLabel = [&](NSString *title, CGFloat y) {
        NSTextField *l = addLabel(v, title, 14, y, W - 28);
        l.font = [NSFont boldSystemFontOfSize:12];
    };

    CGFloat y = H - 34;

    // [General] — same rows and order as the Windows property grid
    groupLabel(@"General", y);
    y -= 26;
    NSButton *convertZeros = addCheck(v, @"ConvertInitialZerosToNumber",
                                      live.convertInitialZerosToNumber, 24, y, W - 48);
    convertZeros.toolTip = @"If true converts strings starting with zeroes (e.g. 0014) to numbers";
    y -= 24;
    NSButton *debugMode = addCheck(v, @"DebugMode", live.debugMode, 24, y, W - 48);
    debugMode.toolTip = @"In debugmode extra diagnostics are output";
    y -= 28;
    NSTextField *maxIntLen = addField(
        v, [NSString stringWithFormat:@"%d", live.maxIntegerStringLength], 24, y, 70);
    addLabel(v, @"MaxIntegerStringLength", 102, y + 2, W - 116);
    maxIntLen.toolTip = @"Maximum length of a numeric string before it's considered a string instead";
    y -= 26;
    NSButton *parseXml = addCheck(v, @"ParseXmlFiles", live.parseXmlFiles, 24, y, W - 48);
    parseXml.toolTip = @"(Experimental) Read XML files and try to find line-similar entries";
    y -= 24;
    NSButton *saveCache = addCheck(v, @"SaveQueryCache", live.saveQueryCache, 24, y, W - 48);
    saveCache.toolTip = @"Saves the query cache to disk between boots";
    y -= 28;
    NSTextField *separators = addField(v, ns(live.separators), 24, y, 70);
    addLabel(v, @"Separators", 102, y + 2, W - 116);
    separators.toolTip = @"Separators that are detected automatically (\\t = tab)";
    y -= 26;
    NSButton *nppStyling = addCheck(v, @"UseNppStyling", live.useNppStyling, 24, y, W - 48);
    nppStyling.toolTip = @"Use colors from the editor theme";

    // [Generation]
    y -= 32;
    groupLabel(@"Generation", y);
    y -= 28;
    NSTextField *quoteChar = addField(v, ns(live.defaultQuoteChar), 24, y, 70);
    addLabel(v, @"DefaultQuoteChar", 102, y + 2, W - 116);
    quoteChar.toolTip = @"Default quote escape character when quotes exists inside text";
    y -= 28;
    NSTextField *defaultSep = addField(v, ns(live.defaultSeparator), 24, y, 70);
    addLabel(v, @"DefaultSeparator", 102, y + 2, W - 116);
    defaultSep.toolTip = @"Default separators when generating CSV";
    y -= 26;
    NSButton *origHeaders = addCheck(v, @"UseOriginalColumnHeadersOnGeneratedCsv",
                                     live.useOriginalColumnHeadersOnGeneratedCsv,
                                     24, y, W - 48);
    origHeaders.toolTip = @"Use original headers when generating a new CSV (only works on THIS-queries)";

    // [SQL]
    y -= 32;
    groupLabel(@"SQL", y);
    y -= 28;
    NSTextField *database = addField(v, ns(live.database), 24, y, 180);
    addLabel(v, @"Database", 212, y + 2, W - 226);
    database.toolTip = @"A file path, or ':memory:' for an in-memory database";
    y -= 26;
    NSButton *detectTypes = addCheck(v, @"DetectDbColumnTypes", live.detectDbColumnTypes,
                                     24, y, W - 48);
    detectTypes.toolTip = @"If true guesses the column types when creating database table";
    y -= 28;
    addField(v, @"SQLite", 24, y, 70).enabled = NO;
    addLabel(v, @"StorageProvider (macOS: SQLite only)", 102, y + 2, W - 116);

    if (!runDialog(win, ctl, @"Ok", @"Cancel")) return NO;

    // Build the edited copy
    CqSettings copy = live;
    copy.convertInitialZerosToNumber = convertZeros.state == NSControlStateValueOn;
    copy.debugMode = debugMode.state == NSControlStateValueOn;
    copy.maxIntegerStringLength = (int)maxIntLen.integerValue;
    copy.parseXmlFiles = parseXml.state == NSControlStateValueOn;
    copy.saveQueryCache = saveCache.state == NSControlStateValueOn;
    copy.separators = separators.stringValue.UTF8String ?: "";
    copy.useNppStyling = nppStyling.state == NSControlStateValueOn;
    copy.defaultQuoteChar = quoteChar.stringValue.UTF8String ?: "";
    copy.defaultSeparator = defaultSep.stringValue.UTF8String ?: "";
    copy.useOriginalColumnHeadersOnGeneratedCsv = origHeaders.state == NSControlStateValueOn;
    copy.database = database.stringValue.UTF8String ?: "";
    copy.detectDbColumnTypes = detectTypes.state == NSControlStateValueOn;
    if (copy.database.empty()) copy.database = ":memory:";

    // No changes → nothing to do (SettingsBase compared property by property)
    bool changed =
        copy.convertInitialZerosToNumber != live.convertInitialZerosToNumber ||
        copy.debugMode != live.debugMode ||
        copy.maxIntegerStringLength != live.maxIntegerStringLength ||
        copy.parseXmlFiles != live.parseXmlFiles ||
        copy.saveQueryCache != live.saveQueryCache ||
        copy.separators != live.separators ||
        copy.useNppStyling != live.useNppStyling ||
        copy.defaultQuoteChar != live.defaultQuoteChar ||
        copy.defaultSeparator != live.defaultSeparator ||
        copy.useOriginalColumnHeadersOnGeneratedCsv !=
            live.useOriginalColumnHeadersOnGeneratedCsv ||
        copy.database != live.database ||
        copy.detectDbColumnTypes != live.detectDbColumnTypes;
    if (!changed) return NO;

    // Main.OnValidateChanges: test the new database before accepting
    if (copy.database != live.database && validateDatabase) {
        NSString *error = nil;
        if (!validateDatabase(ns(copy.database), &error)) {
            NSAlert *a = [NSAlert new];
            a.messageText = @"CSV Query Error";
            a.informativeText = error ?: @"Could not open the database.";
            [a runModal];
            return NO;  // Windows canceled the change on validation failure
        }
    }

    live = copy;
    cqSettingsSave();
    cqApplyEngineConfig();
    return YES;
}

// ── About (Main.AboutCsvQuery) ─────────────────────────────────────────────

void cqShowAboutDialog(void) {
    NSAlert *a = [NSAlert new];
    a.messageText = @"About CSV Query";
    a.informativeText =
        @"CSV Query v" @CQ_VERSION @"\n\n"
        @"Allows SQL queries against CSV files.\n\n"
        @"The SQL syntax is the same as SQLite.\n"
        @"The table \"THIS\" represents the current file.\n\n"
        @"Original Windows plugin by jokedst@gmail.com\n"
        @"macOS port for Nextpad++.\n"
        @"License: GPL v3";
    [a addButtonWithTitle:@"Ok"];
    [a runModal];
}
