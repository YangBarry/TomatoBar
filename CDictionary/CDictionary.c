#include "CDictionary.h"

#include <CoreServices/CoreServices.h> /* DCSDictionaryRef, DCSCopyTextDefinition */
#include <dlfcn.h>
#include <stdlib.h>

/*
 * DCSCopyTextDefinition() is public API. To *target* a specific dictionary we
 * need two functions that Apple ships but doesn't publicly declare. We resolve
 * them at runtime with dlsym() so a missing symbol degrades gracefully (the app
 * just falls back to Apple's translation engine) instead of failing to launch.
 */
typedef CFTypeRef (*copy_available_dictionaries_fn)(void);
typedef CFStringRef (*dictionary_get_name_fn)(DCSDictionaryRef);

static copy_available_dictionaries_fn resolve_copy_available(void) {
    static copy_available_dictionaries_fn fn = NULL;
    static int tried = 0;
    if (!tried) {
        tried = 1;
        fn = (copy_available_dictionaries_fn)dlsym(RTLD_DEFAULT, "DCSCopyAvailableDictionaries");
    }
    return fn;
}

static dictionary_get_name_fn resolve_get_name(void) {
    static dictionary_get_name_fn fn = NULL;
    static int tried = 0;
    if (!tried) {
        tried = 1;
        fn = (dictionary_get_name_fn)dlsym(RTLD_DEFAULT, "DCSDictionaryGetName");
    }
    return fn;
}

static int g_initialized = 0;
static DCSDictionaryRef g_bilingual = NULL;
static CFTypeRef g_dicts = NULL; /* held for the process lifetime to keep g_bilingual valid */

/* Identify the Simplified-Chinese <-> English bilingual dictionary.
 *
 * On current macOS it is named "牛津英汉汉英词典"; the simplified markers
 * "英汉" / "汉英" (note 汉, not the traditional 漢) match it while excluding the
 * monolingual "现代汉语规范词典" and the traditional-character dictionaries
 * ("譯典通英漢雙向字典", "漢英對照成語詞典", …). Older macOS versions named it
 * "简体中文 – English", so we accept that spelling too. */
static int name_is_bilingual(CFStringRef name) {
    if (!name) return 0;
    if (CFStringFind(name, CFSTR("英汉"), 0).location != kCFNotFound) return 1;
    if (CFStringFind(name, CFSTR("汉英"), 0).location != kCFNotFound) return 1;

    int has_english =
        CFStringFind(name, CFSTR("English"), kCFCompareCaseInsensitive).location != kCFNotFound;
    int has_schinese =
        CFStringFind(name, CFSTR("简体中文"), 0).location != kCFNotFound ||
        CFStringFind(name, CFSTR("Simplified Chinese"), kCFCompareCaseInsensitive).location != kCFNotFound;
    return has_english && has_schinese;
}

static void pick_bilingual(CFTypeRef dicts, dictionary_get_name_fn get_name) {
    CFIndex count = 0;
    const void **values = NULL;
    CFTypeID tid = CFGetTypeID(dicts);

    /* DCSCopyAvailableDictionaries has historically returned either a CFSet or
     * a CFArray depending on the OS version, so handle both. */
    if (tid == CFArrayGetTypeID()) {
        CFArrayRef arr = (CFArrayRef)dicts;
        count = CFArrayGetCount(arr);
        if (count <= 0) return;
        values = (const void **)malloc(sizeof(void *) * (size_t)count);
        if (!values) return;
        CFArrayGetValues(arr, CFRangeMake(0, count), values);
    } else if (tid == CFSetGetTypeID()) {
        CFSetRef set = (CFSetRef)dicts;
        count = CFSetGetCount(set);
        if (count <= 0) return;
        values = (const void **)malloc(sizeof(void *) * (size_t)count);
        if (!values) return;
        CFSetGetValues(set, values);
    } else {
        return;
    }

    for (CFIndex i = 0; i < count; i++) {
        DCSDictionaryRef d = (DCSDictionaryRef)values[i];
        if (name_is_bilingual(get_name(d))) {
            g_bilingual = d;
            break;
        }
    }
    free(values);
}

static void init_bilingual(void) {
    if (g_initialized) return;
    g_initialized = 1;

    copy_available_dictionaries_fn copy_available = resolve_copy_available();
    dictionary_get_name_fn get_name = resolve_get_name();
    if (!copy_available || !get_name) return;

    CFTypeRef dicts = copy_available();
    if (!dicts) return;
    g_dicts = dicts; /* intentionally retained for the app's lifetime */
    pick_bilingual(dicts, get_name);
}

bool cdict_bilingual_available(void) {
    init_bilingual();
    return g_bilingual != NULL;
}

char *cdict_lookup(const char *term) {
    if (!term) return NULL;
    init_bilingual();
    if (!g_bilingual) return NULL;

    CFStringRef cf_term = CFStringCreateWithCString(kCFAllocatorDefault, term, kCFStringEncodingUTF8);
    if (!cf_term) return NULL;

    CFIndex len = CFStringGetLength(cf_term);
    CFStringRef def = DCSCopyTextDefinition(g_bilingual, cf_term, CFRangeMake(0, len));
    CFRelease(cf_term);
    if (!def) return NULL;

    CFIndex def_len = CFStringGetLength(def);
    CFIndex buf_size = CFStringGetMaximumSizeForEncoding(def_len, kCFStringEncodingUTF8) + 1;
    char *buf = (char *)malloc((size_t)buf_size);
    char *result = NULL;
    if (buf && CFStringGetCString(def, buf, buf_size, kCFStringEncodingUTF8)) {
        result = buf;
    } else {
        free(buf);
    }
    CFRelease(def);
    return result;
}
