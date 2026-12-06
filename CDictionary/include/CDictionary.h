#ifndef CDICTIONARY_H
#define CDICTIONARY_H

#include <stdbool.h>

// Thin wrapper around macOS DictionaryServices, targeting the built-in
// "简体中文 – English" bilingual dictionary specifically (so an English word
// returns its Chinese meaning rather than an English-only definition).

// Returns true if the bilingual dictionary is present on this Mac.
bool cdict_bilingual_available(void);

// Looks up `term` (UTF-8) in the bilingual dictionary.
// Returns a newly malloc'd UTF-8 C string the caller must free(), or NULL if
// the word isn't found / the dictionary isn't available.
char *cdict_lookup(const char *term);

#endif /* CDICTIONARY_H */
