// CsvQuery.macos — XmlSettingsMac.mm: NSXMLParser-based port of
// Csv/XmlSettings.cs (the experimental Settings.ParseXmlFiles mode).
//
// Divergences from the C# XmlReader original, both on degenerate input only:
//  - NSXMLParser can't distinguish <row/> from <row></row>, so a self-closing
//    line element yields an all-empty row where XmlReader skipped it.
//  - Missing fields land as "" (SQL empty string) instead of NULL.

#import <Foundation/Foundation.h>

#include "XmlSettingsMac.h"

#include <map>
#include <vector>

// ── analyze delegate ────────────────────────────────────────────────────────

@interface CqXmlAnalyzeDelegate : NSObject <NSXMLParserDelegate> {
  @public
    // element name → (count, ordered unique sub-element names)
    std::map<std::string, std::pair<int, std::vector<std::string>>> elems;
    std::vector<std::string> insertionOrder;
    std::vector<std::string> parents;
}
@end

@implementation CqXmlAnalyzeDelegate
- (void)parser:(NSXMLParser *)parser
    didStartElement:(NSString *)elementName
       namespaceURI:(NSString *)ns
      qualifiedName:(NSString *)qName
         attributes:(NSDictionary *)attrs {
    std::string name = elementName.UTF8String ?: "";
    if (!parents.empty()) {
        auto &siblings = elems[parents.back()].second;
        bool found = false;
        for (const auto &s : siblings)
            if (s == name) { found = true; break; }
        if (!found) siblings.push_back(name);
    }
    auto it = elems.find(name);
    if (it == elems.end()) {
        elems[name] = {1, {}};
        insertionOrder.push_back(name);
    } else
        it->second.first++;
    parents.push_back(name);
}
- (void)parser:(NSXMLParser *)parser
    didEndElement:(NSString *)elementName
     namespaceURI:(NSString *)ns
    qualifiedName:(NSString *)qName {
    if (!parents.empty()) parents.pop_back();
}
@end

// ── parse delegate ──────────────────────────────────────────────────────────

@interface CqXmlParseDelegate : NSObject <NSXMLParserDelegate> {
  @public
    std::string lineElement;
    std::vector<std::string> fieldNames;  // lower-cased for matching
    std::vector<std::string> fieldNamesOriginal;
    cq::Rows rows;

    std::vector<std::string> *values;  // current row or nullptr
    long inColumn;
    long lineDepth;
    long depth;
}
@end

static std::string cqLower(std::string s) {
    for (auto &c : s) c = (char)tolower((unsigned char)c);
    return s;
}

@implementation CqXmlParseDelegate
- (instancetype)init {
    if ((self = [super init])) {
        values = nullptr;
        inColumn = -1;
        lineDepth = -1;
        depth = 0;
    }
    return self;
}
- (void)dealloc {
    delete values;
}
- (void)parser:(NSXMLParser *)parser
    didStartElement:(NSString *)elementName
       namespaceURI:(NSString *)ns
      qualifiedName:(NSString *)qName
         attributes:(NSDictionary *)attrs {
    std::string name = elementName.UTF8String ?: "";
    if (name == lineElement && !values) {
        values = new std::vector<std::string>(fieldNames.size());
        lineDepth = depth;
    } else if (values && inColumn == -1) {
        std::string lower = cqLower(name);
        for (size_t i = 0; i < fieldNames.size(); i++)
            if (fieldNames[i] == lower) {
                inColumn = (long)i;
                break;
            }
    }
    depth++;
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    if (values && inColumn >= 0)
        (*values)[(size_t)inColumn] += string.UTF8String ?: "";
}
- (void)parser:(NSXMLParser *)parser
    didEndElement:(NSString *)elementName
     namespaceURI:(NSString *)ns
    qualifiedName:(NSString *)qName {
    depth--;
    std::string name = elementName.UTF8String ?: "";
    if (values && name == lineElement && depth == lineDepth) {
        rows.push_back(*values);
        delete values;
        values = nullptr;
        inColumn = -1;
    } else if (depth == lineDepth + 1) {
        inColumn = -1;
    }
}
@end

// ── C++ entry points ────────────────────────────────────────────────────────

namespace cq {

static NSXMLParser *makeParser(const std::string &text, id<NSXMLParserDelegate> delegate) {
    NSData *data = [NSData dataWithBytes:text.data() length:text.size()];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
    parser.delegate = delegate;
    return parser;
}

bool xmlTryAnalyze(const std::string &text, CsvSettings *out) {
    CqXmlAnalyzeDelegate *d = [CqXmlAnalyzeDelegate new];
    @autoreleasepool {
        [makeParser(text, d) parse];  // errors just stop the scan, like the
                                      // C# catch (XmlException)
    }

    // Best candidate: count > 1 and > 1 distinct sub-elements, most
    // occurrences first (insertion order breaks ties, like the C# OrderBy).
    const std::string *bestName = nullptr;
    int bestCount = 0;
    for (const auto &name : d->insertionOrder) {
        const auto &facts = d->elems[name];
        if (facts.first > 1 && facts.second.size() > 1 && facts.first > bestCount) {
            bestName = &name;
            bestCount = facts.first;
        }
    }
    if (!bestName) return false;

    CsvSettings result;
    result.separator = '<';   // XmlSettings ctor
    result.hasHeader = 0;
    result.xmlLineElement = *bestName;
    result.fieldNames = d->elems[*bestName].second;
    *out = result;
    return true;
}

Rows xmlParse(const CsvSettings &settings, const std::string &text) {
    CqXmlParseDelegate *d = [CqXmlParseDelegate new];
    d->lineElement = settings.xmlLineElement;
    for (const auto &f : settings.fieldNames) d->fieldNames.push_back(cqLower(f));
    @autoreleasepool {
        [makeParser(text, d) parse];
    }
    return std::move(d->rows);
}

}  // namespace cq
