// CsvQuery.macos — QueryPanel.h: the docked CSV Query window.
// Port of Forms/QueryWindow.cs: query box (with history/autocomplete),
// Execute + Read File buttons, results grid with context menu, plus the
// parse/execute orchestration and the SQLite storage instance (Main.DataStorage).

#pragma once

#import <Cocoa/Cocoa.h>

#include "NppPluginInterfaceMac.h"
#include "engine/CsvEngine.h"

void cqPanelInit(NppData *npp);

// The panel's content view (created lazily on first call).
NSView *cqPanelView(void);

// QueryWindow.StartAnalysis — analyze the current document and parse it.
// When silent, undetectable settings just do nothing (no dialog).
void cqPanelStartAnalysis(bool silent);

// QueryWindow.StartParse — parse the current document with given settings.
void cqPanelStartParse(const cq::CsvSettings &settings);

// QueryWindow.ExecuteQuery — put `query` in the box and execute it.
void cqPanelExecuteQuery(NSString *query);

// QueryWindow.ApplyStyling — editor-theme colors on/off (UseNppStyling).
void cqPanelApplyStyling(bool active);

// (Re)create the data storage from cqSettings().database — Main.CreateDataStorage.
// Returns false (with an error alert, falling back to in-memory) on failure.
void cqPanelRecreateStorage(void);

// Analyze up to the first 10000 chars of the current document and return the
// guessed separator, or '\0' (used by "Manual parse settings").
char cqPanelGuessSeparator(void);

void cqPanelShutdown(void);
