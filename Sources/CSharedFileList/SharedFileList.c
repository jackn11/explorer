#include "CSharedFileList.h"

#include <Block.h>
#include <CoreServices/CoreServices.h>
#include <stdbool.h>
#include <stdlib.h>

struct EXPSharedList {
    /// Never NULL and never replaced after creation.
    LSSharedFileListRef list;
    /// The change handler. Read and written on the main thread only.
    void (^handler)(void);
    /// Whether `list` is being observed on the main run loop. Main thread only.
    bool observing;
};

// Everything below calls LSSharedFileList, all of which is deprecated ("No longer supported", 10.11) and
// still the one public way to read (and change) Finder's sidebar lists. This is the only place in Explorer
// that silences the deprecation warning.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

EXPSharedListRef EXPSharedListCreate(EXPSharedListKind kind) {
    CFStringRef type = NULL;
    switch (kind) {
        case EXPSharedListKindFavoriteItems: type = kLSSharedFileListFavoriteItems; break;
        case EXPSharedListKindFavoriteVolumes: type = kLSSharedFileListFavoriteVolumes; break;
    }
    if (type == NULL) {
        return NULL;
    }
    LSSharedFileListRef list = LSSharedFileListCreate(kCFAllocatorDefault, type, NULL);
    if (list == NULL) {
        return NULL;
    }
    struct EXPSharedList *result = calloc(1, sizeof(struct EXPSharedList));
    if (result == NULL) {
        CFRelease(list);
        return NULL;
    }
    result->list = list;
    return result;
}

/// The function LSSharedFileList calls on the main run loop after a change.
static void EXPSharedListChanged(LSSharedFileListRef changedList, void *context) {
    (void)changedList;
    struct EXPSharedList *list = context;
    if (list != NULL && list->handler != NULL) {
        list->handler();
    }
}

void EXPSharedListSetChangeHandler(EXPSharedListRef list, void (^handler)(void)) {
    if (list->observing) {
        LSSharedFileListRemoveObserver(list->list, CFRunLoopGetMain(), kCFRunLoopCommonModes,
                                       EXPSharedListChanged, list);
        list->observing = false;
    }
    if (list->handler != NULL) {
        Block_release(list->handler);
        list->handler = NULL;
    }
    if (handler != NULL) {
        list->handler = Block_copy(handler);
        LSSharedFileListAddObserver(list->list, CFRunLoopGetMain(), kCFRunLoopCommonModes,
                                    EXPSharedListChanged, list);
        list->observing = true;
    }
}

void EXPSharedListDestroy(EXPSharedListRef list) {
    EXPSharedListSetChangeHandler(list, NULL);
    CFRelease(list->list);
    free(list);
}

uint32_t EXPSharedListGetSeed(EXPSharedListRef list) {
    return LSSharedFileListGetSeedValue(list->list);
}

CFTypeRef EXPSharedListCopyProperty(EXPSharedListRef list, CFStringRef name) {
    return LSSharedFileListCopyProperty(list->list, name);
}

CFArrayRef EXPSharedListCopyItems(EXPSharedListRef list, CFArrayRef propertyNames, uint32_t *outSeed) {
    UInt32 seed = 0;
    CFArrayRef snapshot = LSSharedFileListCopySnapshot(list->list, &seed);
    if (snapshot == NULL) {
        return NULL;
    }
    if (outSeed != NULL) {
        *outSeed = seed;
    }
    CFIndex count = CFArrayGetCount(snapshot);
    CFIndex propertyCount = propertyNames != NULL ? CFArrayGetCount(propertyNames) : 0;
    CFMutableArrayRef result = CFArrayCreateMutable(kCFAllocatorDefault, count, &kCFTypeArrayCallBacks);
    for (CFIndex index = 0; index < count; index++) {
        LSSharedFileListItemRef item = (LSSharedFileListItemRef)CFArrayGetValueAtIndex(snapshot, index);
        CFMutableDictionaryRef entry = CFDictionaryCreateMutable(kCFAllocatorDefault, 4,
                                                                 &kCFTypeDictionaryKeyCallBacks,
                                                                 &kCFTypeDictionaryValueCallBacks);

        SInt64 identifier = (SInt64)LSSharedFileListItemGetID(item);
        CFNumberRef identifierNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &identifier);
        CFDictionarySetValue(entry, CFSTR(EXPSharedListItemIDKey), identifierNumber);
        CFRelease(identifierNumber);

        // The header promises a name, but a list entry written by another program may have none.
        CFStringRef name = LSSharedFileListItemCopyDisplayName(item);
        CFDictionarySetValue(entry, CFSTR(EXPSharedListItemNameKey), name != NULL ? name : CFSTR(""));
        if (name != NULL) {
            CFRelease(name);
        }

        // Never mount a volume and never show a dialog to find an item: one that needs either stays
        // unresolved, and Explorer shows it dimmed.
        CFURLRef url = LSSharedFileListItemCopyResolvedURL(
            item, kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes, NULL);
        if (url != NULL) {
            CFDictionarySetValue(entry, CFSTR(EXPSharedListItemURLKey), url);
            CFRelease(url);
        }

        CFMutableDictionaryRef properties = CFDictionaryCreateMutable(kCFAllocatorDefault, propertyCount,
                                                                      &kCFTypeDictionaryKeyCallBacks,
                                                                      &kCFTypeDictionaryValueCallBacks);
        for (CFIndex propertyIndex = 0; propertyIndex < propertyCount; propertyIndex++) {
            CFTypeRef propertyName = CFArrayGetValueAtIndex(propertyNames, propertyIndex);
            if (propertyName == NULL || CFGetTypeID(propertyName) != CFStringGetTypeID()) {
                continue;
            }
            CFTypeRef value = LSSharedFileListItemCopyProperty(item, (CFStringRef)propertyName);
            if (value != NULL) {
                CFDictionarySetValue(properties, propertyName, value);
                CFRelease(value);
            }
        }
        CFDictionarySetValue(entry, CFSTR(EXPSharedListItemPropertiesKey), properties);
        CFRelease(properties);

        CFArrayAppendValue(result, entry);
        CFRelease(entry);
    }
    CFRelease(snapshot);
    return result;
}

/// The list's item with this identifier, retained, or NULL. The caller releases it.
static LSSharedFileListItemRef EXPSharedListCopyItemWithID(LSSharedFileListRef list, uint32_t itemID) {
    UInt32 seed = 0;
    CFArrayRef snapshot = LSSharedFileListCopySnapshot(list, &seed);
    if (snapshot == NULL) {
        return NULL;
    }
    LSSharedFileListItemRef found = NULL;
    CFIndex count = CFArrayGetCount(snapshot);
    for (CFIndex index = 0; index < count; index++) {
        LSSharedFileListItemRef item = (LSSharedFileListItemRef)CFArrayGetValueAtIndex(snapshot, index);
        if (LSSharedFileListItemGetID(item) == itemID) {
            found = (LSSharedFileListItemRef)CFRetain(item);
            break;
        }
    }
    CFRelease(snapshot);
    return found;
}

/// The item an added or moved one goes after, for a place. `*owned` says whether the caller must release
/// it (the two markers for "first" and "last" are constants). NULL when `afterID` names no item.
static LSSharedFileListItemRef EXPSharedListAnchor(LSSharedFileListRef list, EXPSharedListPlace place, uint32_t afterID,
                                                   bool *owned) {
    *owned = false;
    switch (place) {
        case EXPSharedListPlaceFirst: return kLSSharedFileListItemBeforeFirst;
        case EXPSharedListPlaceLast: return kLSSharedFileListItemLast;
        case EXPSharedListPlaceAfterItem: {
            LSSharedFileListItemRef item = EXPSharedListCopyItemWithID(list, afterID);
            *owned = item != NULL;
            return item;
        }
    }
    return NULL;
}

bool EXPSharedListInsertURL(EXPSharedListRef list, CFURLRef url, EXPSharedListPlace place, uint32_t afterID,
                            uint32_t *outID) {
    bool owned = false;
    LSSharedFileListItemRef anchor = EXPSharedListAnchor(list->list, place, afterID, &owned);
    if (anchor == NULL) {
        // The item it should follow is gone: the new one goes last.
        anchor = kLSSharedFileListItemLast;
    }
    LSSharedFileListItemRef added = LSSharedFileListInsertItemURL(list->list, anchor, NULL, NULL, url, NULL, NULL);
    if (owned) {
        CFRelease(anchor);
    }
    if (added == NULL) {
        return false;
    }
    if (outID != NULL) {
        *outID = LSSharedFileListItemGetID(added);
    }
    CFRelease(added);
    return true;
}

bool EXPSharedListRemoveItem(EXPSharedListRef list, uint32_t itemID) {
    LSSharedFileListItemRef item = EXPSharedListCopyItemWithID(list->list, itemID);
    if (item == NULL) {
        return false;
    }
    OSStatus status = LSSharedFileListItemRemove(list->list, item);
    CFRelease(item);
    return status == noErr;
}

bool EXPSharedListMoveItem(EXPSharedListRef list, uint32_t itemID, EXPSharedListPlace place, uint32_t afterID) {
    LSSharedFileListItemRef item = EXPSharedListCopyItemWithID(list->list, itemID);
    if (item == NULL) {
        return false;
    }
    bool owned = false;
    LSSharedFileListItemRef anchor = EXPSharedListAnchor(list->list, place, afterID, &owned);
    if (anchor == NULL) {
        CFRelease(item);
        return false;
    }
    OSStatus status = LSSharedFileListItemMove(list->list, item, anchor);
    if (owned) {
        CFRelease(anchor);
    }
    CFRelease(item);
    return status == noErr;
}

#pragma clang diagnostic pop
