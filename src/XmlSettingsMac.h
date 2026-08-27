// CsvQuery.macos — XmlSettingsMac.h: the experimental ParseXmlFiles mode.
// Port of Csv/XmlSettings.cs using NSXMLParser (the C# original used
// System.Xml.XmlReader). Finds the most common repeated element that has >1
// distinct sub-elements and treats each occurrence as a row.

#pragma once

#include "engine/CsvEngine.h"

namespace cq {

// XmlSettings.TryAnalyze — returns true and fills `out` (xmlLineElement +
// fieldNames set) when `text` looks like row-shaped XML.
bool xmlTryAnalyze(const std::string &text, CsvSettings *out);

// XmlSettings.Parse — parse rows out of an XML document per the settings
// produced by xmlTryAnalyze. Missing fields come back as empty strings.
Rows xmlParse(const CsvSettings &settings, const std::string &text);

}  // namespace cq
