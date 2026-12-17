#include "Markup.h"
#include <libxml/HTMLparser.h>
#include <libxml/parser.h>
#include <libxml/tree.h>

// No entity substitution, external DTD loading, XInclude, executable markup or networking.
void *td_parse(const void *bytes, int count, int html) {
    if (count <= 0 || count > 8388608) return NULL;
    if (html) {
        return htmlReadMemory(bytes, count, NULL, "UTF-8",
            HTML_PARSE_NONET | HTML_PARSE_NOERROR | HTML_PARSE_NOWARNING |
            HTML_PARSE_RECOVER | HTML_PARSE_COMPACT);
    }
    xmlDocPtr doc = xmlReadMemory(bytes, count, NULL, NULL,
        XML_PARSE_NONET | XML_PARSE_NOERROR | XML_PARSE_NOWARNING | XML_PARSE_COMPACT);
    if (doc && (doc->intSubset || doc->extSubset)) {
        xmlFreeDoc(doc);
        return NULL;
    }
    return doc;
}
void td_release(void *doc) { xmlFreeDoc(doc); }
void *td_root(void *doc) { return xmlDocGetRootElement(doc); }
void *td_child(void *node) { return ((xmlNodePtr)node)->children; }
void *td_next(void *node) { return ((xmlNodePtr)node)->next; }
int td_has_hidden(void *node) { return xmlHasProp((xmlNodePtr)node, BAD_CAST "hidden") != NULL; }
int td_type(void *node) { return ((xmlNodePtr)node)->type; }
const char *td_name(void *node) { return (const char *)((xmlNodePtr)node)->name; }
const char *td_prefix(void *node) {
    xmlNodePtr n = node;
    return n->type == XML_ELEMENT_NODE && n->ns ? (const char *)n->ns->prefix : NULL;
}
const char *td_chars(void *node) {
    xmlNodePtr n = node;
    if (n->type != XML_TEXT_NODE && n->type != XML_CDATA_SECTION_NODE) return NULL;
    return (const char *)n->content;
}
char *td_copy_text(void *node) { return (char *)xmlNodeGetContent(node); }
char *td_copy_attr(void *node, const char *key) {
    return (char *)xmlGetProp(node, (const xmlChar *)key);
}
void td_free_string(char *value) { xmlFree(value); }
