// CqProbe — in-app probe for CsvQuery.macos. NOT part of the plugin.
// Installs as plugins/CqProbe/CqProbe.dylib next to CsvQuery; drives the real
// app from NPPN_READY, writes [PASS]/[FAIL] + RESULT to
// /tmp/claude-502/g08f-probe/cq-probe.log, touches .../cq-probe-done.
// Pattern: repeating NSTimer pump + due-time ledger (bead nppmac-c3e.19).
//
// Compile:
//   clang++ -std=c++17 -fobjc-arc -ObjC++ -dynamiclib -O2 -arch arm64 -arch x86_64 \
//     -I ../../notepad-plus-plus-macos/src -I ../../notepad-plus-plus-macos/scintilla/include \
//     -framework Cocoa probe/CqProbe.mm -o probe/CqProbe.dylib

#import <Cocoa/Cocoa.h>
#include <sys/stat.h>
#include <cstdio>
#include <cstring>
#include <string>
#include "Scintilla.h"
#include "NppPluginInterfaceMac.h"

#define IDM_FILE_CLOSE 41003
static const char *kDir = "/tmp/claude-502/g08f-probe";
static const char *kCsv = "/tmp/claude-502/g08f-probe/cq.csv";

static NppData g_npp;
static FuncItem g_item[1];
static FILE *g_log = nullptr;
static int g_pass = 0, g_fail = 0;
static NSTimer *g_pump = nil;
static int g_pending = -1;
static CFAbsoluteTime g_due = 0;
static bool g_inPump = false;

static intptr_t npp(uint32_t m, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(g_npp._nppHandle, m, w, l);
}
static intptr_t sci(uint32_t m, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(g_npp._scintillaMainHandle, m, w, l);
}
static void logf(const char *fmt, ...) {
    if (!g_log) return;
    va_list a; va_start(a, fmt); vfprintf(g_log, fmt, a); va_end(a);
    fputc('\n', g_log); fflush(g_log);
}
static void check(bool ok, const char *what) {
    (ok ? g_pass : g_fail)++;
    logf("[%s] %s", ok ? "PASS" : "FAIL", what);
}
static void next(int s, double d) { g_pending = s; g_due = CFAbsoluteTimeGetCurrent() + d; }

static void finish() {
    logf("RESULT: %s (%d pass, %d fail)", g_fail ? "FAILURES" : "ALL PASS", g_pass, g_fail);
    if (g_log) fclose(g_log); g_log = nullptr;
    char p[256]; snprintf(p, sizeof(p), "%s/cq-probe-done", kDir);
    FILE *f = fopen(p, "w"); if (f) fclose(f);
    [g_pump invalidate]; g_pump = nil;
}

static bool invokeMenu(const char *plugin, const char *item) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        if (![top.submenu.title isEqualToString:@"Plugins"]) continue;
        for (NSMenuItem *p in top.submenu.itemArray) {
            if (![p.title isEqualToString:@(plugin)]) continue;
            NSMenu *sub = p.submenu;
            for (NSInteger i = 0; i < (NSInteger)sub.itemArray.count; ++i)
                if ([sub.itemArray[(NSUInteger)i].title isEqualToString:@(item)]) {
                    [sub performActionForItemAtIndex:i];
                    return true;
                }
        }
    }
    return false;
}

// Depth-first view search across all windows.
static NSView *findView(BOOL (^match)(NSView *)) {
    for (NSWindow *w in [NSApp windows]) {
        if (!w.contentView) continue;
        NSMutableArray<NSView *> *q = [NSMutableArray arrayWithObject:w.contentView];
        while (q.count) {
            NSView *v = q.lastObject; [q removeLastObject];
            if (match(v)) return v;
            for (NSView *s in v.subviews) [q addObject:s];
        }
    }
    return nil;
}
static NSButton *findButton(NSString *title) {
    return (NSButton *)findView(^BOOL(NSView *v) {
        return [v isKindOfClass:[NSButton class]] &&
               [((NSButton *)v).title isEqualToString:title] &&
               !v.isHiddenOrHasHiddenAncestor && v.window;
    });
}

static void step(int s) {
    switch (s) {
    case 0: {  // fixture + open
        FILE *f = fopen(kCsv, "w");
        if (f) { fputs("name,qty\napple,3\nbanana,5\ncherry,7\n", f); fclose(f); }
        check(npp(NPPM_DOOPEN, 0, (intptr_t)kCsv) == 1, "DOOPEN cq.csv");
        next(1, 1.5);
        break;
    }
    case 1: {
        check(invokeMenu("CSV Query", "Toggle CSV Query window"),
              "menu 'Toggle CSV Query window' invoked");
        next(2, 1.5);
        break;
    }
    case 2: {
        NSButton *read = findButton(@"Read File");
        check(read != nil, "query panel visible (Read File button on screen)");
        if (read) [read performClick:nil];
        next(3, 2.5);  // parse + auto SELECT * FROM THIS
        break;
    }
    case 3: {
        NSTableView *grid = (NSTableView *)findView(^BOOL(NSView *v) {
            return [v isKindOfClass:NSClassFromString(@"CqTableView")] && v.window;
        });
        check(grid != nil, "CqTableView grid present");
        if (grid) {
            char line[128];
            snprintf(line, sizeof(line), "grid shows 3 data rows (got %ld)", (long)grid.numberOfRows);
            check(grid.numberOfRows == 3, line);
            // columns: name + qty (row numbers are off by default — context-menu toggle)
            snprintf(line, sizeof(line), "grid shows 2 data columns (got %ld)",
                     (long)grid.numberOfColumns);
            check(grid.numberOfColumns == 2, line);
        }
        NSTextField *qbox = (NSTextField *)findView(^BOOL(NSView *v) {
            if (![v isKindOfClass:[NSTextField class]] || !v.window) return NO;
            NSTextField *t = (NSTextField *)v;
            return t.isEditable && [t.stringValue containsString:@"FROM THIS"];
        });
        check(qbox != nil, "query box auto-filled with 'SELECT * FROM THIS'");
        if (qbox) {
            qbox.stringValue = @"SELECT name FROM THIS WHERE qty > 4";
            NSButton *exec = findButton(@"Execute");
            check(exec != nil, "Execute button found");
            if (exec) [exec performClick:nil];
        }
        next(4, 2.0);
        break;
    }
    case 4: {
        NSTableView *grid = (NSTableView *)findView(^BOOL(NSView *v) {
            return [v isKindOfClass:NSClassFromString(@"CqTableView")] && v.window;
        });
        char line[128];
        long rows = grid ? (long)grid.numberOfRows : -1;
        long cols = grid ? (long)grid.numberOfColumns : -1;
        snprintf(line, sizeof(line), "WHERE query: 2 rows (got %ld)", rows);
        check(rows == 2, line);
        snprintf(line, sizeof(line), "WHERE query: 1 column 'name' (got %ld)", cols);
        check(cols == 1, line);
        invokeMenu("CSV Query", "Toggle CSV Query window");   // hide again
        next(5, 1.0);
        break;
    }
    case 5: {
        NSButton *read = findButton(@"Read File");
        check(read == nil, "panel hidden after second toggle");
        sci(SCI_SETSAVEPOINT);
        npp(NPPM_MENUCOMMAND, 0, IDM_FILE_CLOSE);
        next(6, 1.0);
        break;
    }
    case 6: finish(); break;
    }
}

static void pump() {
    if (g_inPump) return;
    g_inPump = true;
    if (g_pending >= 0 && CFAbsoluteTimeGetCurrent() >= g_due) {
        int s = g_pending; g_pending = -1; step(s);
    }
    g_inPump = false;
}

extern "C" {
NPP_EXPORT void setInfo(struct NppData d) { g_npp = d; }
NPP_EXPORT const char *getName() { return "CqProbe"; }
static void noop() {}
NPP_EXPORT FuncItem *getFuncsArray(int *n) {
    strncpy(g_item[0]._itemName, "CqProbe (no-op)", sizeof(g_item[0]._itemName) - 1);
    g_item[0]._pFunc = &noop;
    *n = 1;
    return g_item;
}
NPP_EXPORT void beNotified(SCNotification *n) {
    if (!n || n->nmhdr.code != NPPN_READY) return;
    mkdir("/tmp/claude-502", 0755); mkdir(kDir, 0755);
    char p[256]; snprintf(p, sizeof(p), "%s/cq-probe.log", kDir);
    g_log = fopen(p, "w");
    logf("CqProbe start");
    g_pump = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *) { pump(); }];
    [NSRunLoop.mainRunLoop addTimer:g_pump forMode:NSRunLoopCommonModes];
    next(0, 2.0);
}
NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }
NPP_EXPORT int isUnicode() { return 1; }
}
