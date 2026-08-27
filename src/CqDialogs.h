// CsvQuery.macos — CqDialogs.h: the plugin's dialogs.
// Forms/ParseSettings.cs (reused by three callers with tweaked labels, like
// the Windows code mutated the form's controls), the Settings property-grid
// dialog (SettingsBase.ShowDialog), and the About box (Main.AboutCsvQuery).

#pragma once

#import <Cocoa/Cocoa.h>

#include "engine/CsvEngine.h"

// Configuration for the ParseSettings dialog — mirrors the control tweaks the
// Windows callers made on the form before ShowDialog().
struct CqParseDialogConfig {
    NSString *mainLabel;    // nil → the default detection-failed text
    NSString *okTitle;      // nil → "Try again"
    BOOL hideCommentChar;   // generate mode hides the comment-char row
    BOOL headerTwoState;    // generate mode: two-state "Create header row"
    NSString *headerTitle;  // nil → "First row is headers (yes/no/unknown)"
};

// Runs the dialog modally. `settings` carries the initial values in and the
// user's values out. Returns YES on OK ("Try again"), NO on Cancel.
BOOL cqRunParseSettingsDialog(const CqParseDialogConfig &config,
                              cq::CsvSettings *settings);

// The Settings dialog (grouped form standing in for the WinForms
// PropertyGrid). Edits a copy; on OK, if the database changed, calls the
// validator with the new value (TestConnection semantics — return NO + an
// error message to reject, in which case nothing is applied, like the
// Windows ValidateChanges cancel path). On success saves the ini and applies
// to cqSettings(). Returns YES when settings changed and were applied — the
// caller diffs its own snapshot to react (recreate storage, restyle, ...).
typedef BOOL (^CqSettingsValidator)(NSString *newDatabase, NSString **errorMessage);
BOOL cqRunSettingsDialog(CqSettingsValidator validateDatabase);

void cqShowAboutDialog(void);
