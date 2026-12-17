#ifndef TIDEREAD_MARKUP_H
#define TIDEREAD_MARKUP_H

// Opaque, borrowed node pointers never escape the lifetime of their document.
void *td_parse(const void *bytes, int count, int html);
void td_release(void *doc);
void *td_root(void *doc);
void *td_child(void *node);
void *td_next(void *node);
int td_type(void *node);
int td_has_hidden(void *node);
const char *td_name(void *node);
const char *td_prefix(void *node);
const char *td_chars(void *node);
char *td_copy_text(void *node);
char *td_copy_attr(void *node, const char *key);
void td_free_string(char *value);

#endif
