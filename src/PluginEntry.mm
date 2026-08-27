// CsvQuery.macos — macOS port of the CSV Query plug-in for Notepad++
// (original Windows plugin by jokedst, https://github.com/jokedst/CsvQuery —
// C#/WinForms + embedded CsharpSqlite; this port is a rewrite against the
// Nextpad++ macOS plugin API, backed by the system libsqlite3).
//
// PluginEntry.mm — plugin contract: menu items (mirroring the Windows menu
// 1:1), docked-panel registration, notification routing, settings lifecycle.
// The MSSQL storage provider is Windows-only and is not ported.

#import <Cocoa/Cocoa.h>

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"

#import "CqDialogs.h"
#import "CqSettings.h"
#import "QueryPanel.h"
#include "engine/SqliteStorage.h"

#include <cstring>
#include <string>

#define PLUGIN_NAME "CsvQuery"
static const int NB_FUNC = 6;

static NppData nppData;
static FuncItem funcItem[NB_FUNC];
static ShortcutKey toggleShortcut;

static uint64_t gPanelHandle = 0;
static NSView *sPanelView = nil;

// Main._lastSeparator — per-buffer remembered manual separator.
static uintptr_t sLastSepBufferId = 0;
static std::string sLastSeparator;  // "\t" style escaped, like the setting

static intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return nppData._sendMessage(nppData._nppHandle, msg, w, l);
}

// ── docked panel (Main.QueryWindowVisible) ─────────────────────────────────

static bool panelIsShown() {
    return sPanelView && sPanelView.window != nil &&
           !sPanelView.hiddenOrHasHiddenAncestor;
}

static void queryWindowVisible(bool haveShow, bool show, bool suppressAnalysis) {
    if (gPanelHandle == 0) {
        sPanelView = cqPanelView();
        intptr_t h = npp(NPPM_DMM_REGISTERPANEL,
                         (uintptr_t)(__bridge void *)sPanelView,
                         (intptr_t)"CSV Query");
        if (h > 0) {
            gPanelHandle = (uint64_t)h;
            // Panel restore across restarts (host ≥ 1.1.0; older hosts return
            // 0 — ignore): FuncItem 0 ("Toggle CSV Query window") re-opens it.
            NppPanelInfo info = {PLUGIN_NAME, 0};
            npp(NPPM_DMM_SETPANELINFO, (uintptr_t)gPanelHandle, (intptr_t)&info);
        }
        if (gPanelHandle == 0) return;

        npp(NPPM_DMM_SHOWPANEL, (uintptr_t)gPanelHandle, 0);
        npp(NPPM_SETMENUITEMCHECK, (uintptr_t)funcItem[0]._cmdID, 1);
        // Analyze current file (Windows did this on first open)
        if (!suppressAnalysis) cqPanelStartAnalysis(true);
        return;
    }

    bool targetShown = haveShow ? show : !panelIsShown();
    npp(targetShown ? NPPM_DMM_SHOWPANEL : NPPM_DMM_HIDEPANEL,
        (uintptr_t)gPanelHandle, 0);
    npp(NPPM_SETMENUITEMCHECK, (uintptr_t)funcItem[0]._cmdID, targetShown ? 1 : 0);
}

// ── menu commands (Main.cs) ────────────────────────────────────────────────

static void cmdToggleQueryWindow() {
    queryWindowVisible(false, false, false);
}

// Main.ParseWithManualSettings
static void cmdManualParseSettings() {
    std::string separator = cqSettings().defaultSeparator;
    uintptr_t bufferId = (uintptr_t)npp(NPPM_GETCURRENTBUFFERID);
    if (sLastSepBufferId == bufferId && !sLastSeparator.empty())
        separator = sLastSeparator;
    else {
        // Analyze text to maybe at least set the separator
        char guessed = cqPanelGuessSeparator();
        if (guessed != '\0')
            separator = guessed == '\t' ? "\\t" : std::string(1, guessed);
    }

    cq::CsvSettings settings;
    settings.separator = cqUnescapeSeparator(separator);
    settings.useQuotes = true;  // useQuotesCheckBox.Checked = true
    settings.hasHeader = -1;

    CqParseDialogConfig config = {};
    config.mainLabel =
        @"Manually enter values for parsing CSV\n\nUse this if detection fails";
    if (!cqRunParseSettingsDialog(config, &settings)) return;

    sLastSepBufferId = bufferId;
    sLastSeparator =
        settings.separator == '\t' ? "\\t" : std::string(1, settings.separator);

    queryWindowVisible(true, true, true);  // QueryWindowVisible(true, true)
    cqPanelStartParse(settings);
}

// Main.ListSqliteTables
static void cmdListParsedFiles() {
    queryWindowVisible(true, true, false);
    cqPanelExecuteQuery(@"SELECT * FROM sqlite_master");
}

static void cmdSettings() {
    CqSettings before = cqSettings();
    BOOL changed = cqRunSettingsDialog(^BOOL(NSString *newDatabase, NSString **error) {
        // Main.OnValidateChanges: open + TestConnection on the new database
        try {
            cq::SqliteStorage probe(newDatabase.UTF8String ?: ":memory:");
            probe.testConnection();
            return YES;
        } catch (const std::exception &e) {
            *error = [NSString
                stringWithFormat:@"Error validating the SQLite database '%@': %s",
                                 newDatabase, e.what()];
            return NO;
        }
    });
    if (!changed) return;

    // Windows recreated the storage on ANY settings change (dropping every
    // parsed table); the port only recreates when the database actually
    // changed, so toggling e.g. DebugMode doesn't wipe parsed files.
    if (before.database != cqSettings().database) cqPanelRecreateStorage();
    if (before.useNppStyling != cqSettings().useNppStyling)
        cqPanelApplyStyling(cqSettings().useNppStyling);
}

static void cmdAbout() {
    cqShowAboutDialog();
}

// ── plugin contract ────────────────────────────────────────────────────────

extern "C" NPP_EXPORT void setInfo(NppData data) {
    nppData = data;
    cqSettingsInit(&nppData);
    cqPanelInit(&nppData);
    cqSettingsLoad();
    cqApplyEngineConfig();

    int idx = 0;
    auto addItem = [&](const char *name, PFUNCPLUGINCMD func,
                       ShortcutKey *shortcut = nullptr) {
        strlcpy(funcItem[idx]._itemName, name, NPP_MENU_ITEM_SIZE);
        funcItem[idx]._pFunc = func;
        funcItem[idx]._init2Check = false;
        funcItem[idx]._pShKey = shortcut;
        idx++;
    };

    // Windows: Ctrl+Alt+C → macOS: ⌘⌥C
    toggleShortcut = {false, true, false, true, 'C'};

    // 1:1 with the Windows plugin's menu (Main.CommandMenuInit).
    addItem("Toggle CSV Query window", cmdToggleQueryWindow, &toggleShortcut);  // 0
    addItem("Manual parse settings", cmdManualParseSettings);                   // 1
    addItem("List parsed files", cmdListParsedFiles);                           // 2
    addItem("", nullptr);                                                       // 3 ---
    addItem("Settings", cmdSettings);                                           // 4
    addItem("About", cmdAbout);                                                 // 5
}

extern "C" NPP_EXPORT const char *getName() {
    return "CSV Query";
}

extern "C" NPP_EXPORT FuncItem *getFuncsArray(int *nbF) {
    *nbF = NB_FUNC;
    return funcItem;
}

extern "C" NPP_EXPORT void beNotified(SCNotification *n) {
    switch (n->nmhdr.code) {
        case NPPN_TBMODIFICATION:
            // Main.SetToolBarIcon — the host loads
            // <plugins>/CsvQuery/toolbar.png (and toolbar_dark.png in dark mode).
            npp(NPPM_ADDTOOLBARICON_FORDARKMODE, (uintptr_t)funcItem[0]._cmdID,
                (intptr_t)"toolbar.png");
            break;

        case NPPN_BUFFERACTIVATED:
            // Windows refreshed UseNppStyling colors on NPPN_WORDSTYLESUPDATED;
            // this host doesn't emit that notification, so refresh when the
            // active buffer changes (covers theme/lexer switches cheaply).
            if (gPanelHandle && cqSettings().useNppStyling)
                cqPanelApplyStyling(true);
            break;

        case NPPN_SHUTDOWN:
            cqSettingsSave();  // Main.PluginCleanUp
            if (gPanelHandle > 0) {
                npp(NPPM_DMM_UNREGISTERPANEL, (uintptr_t)gPanelHandle, 0);
                gPanelHandle = 0;
            }
            sPanelView = nil;
            cqPanelShutdown();
            break;

        default:
            break;
    }
}

extern "C" NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) {
    return 1;
}
