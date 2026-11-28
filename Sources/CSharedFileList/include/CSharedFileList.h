// Finder's sidebar lists, read through LSSharedFileList.
//
// Why this is C: the LSSharedFileList functions are deprecated ("No longer supported", macOS 10.11) but are
// what Finder 27.0 itself still calls, and they are the only public way to read its Favorites and Locations
// lists. Their list-name constants are mutable C globals and their results come back unmanaged, which Swift 6
// code should not touch, and every call needs a deprecation pragma. So the calls, the pragma and the manual
// memory management all live in SharedFileList.c, and Swift sees only the small interface below, which hands
// out plain Core Foundation values that Swift manages itself.
//
// Three calls change a list: a favourite is added, removed or moved (the last three functions below). They
// change Finder's own sidebar, and with it the sidebar of every app's Open and Save windows, so the app
// calls them only for the Favorites list and only after the user has said yes to that once.
// Nothing else here writes.
//
// ExplorerSystem's FinderSidebarLists is the only user.
#ifndef CSHAREDFILELIST_H
#define CSHAREDFILELIST_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>

CF_ASSUME_NONNULL_BEGIN

/// Marks a block parameter as callable from any thread, so Swift asks for a `@Sendable` closure.
#define EXP_SWIFT_SENDABLE __attribute__((swift_attr("@Sendable")))

/// Which of Finder's lists to open.
typedef CF_ENUM(int32_t, EXPSharedListKind) {
    /// The sidebar's Favorites (`kLSSharedFileListFavoriteItems`).
    EXPSharedListKindFavoriteItems = 0,
    /// The sidebar's Locations (`kLSSharedFileListFavoriteVolumes`): the special rows (AirDrop, Trash,
    /// iCloud Drive, the home folder), the volumes Finder has seen, and the switches that say which kinds
    /// of volume are shown.
    EXPSharedListKindFavoriteVolumes = 1,
};

/// An open list. Create it once and keep it for as long as changes should be observed.
typedef struct EXPSharedList *EXPSharedListRef;

/// Keys of the dictionaries `EXPSharedListCopyItems` returns.
/// The item's identifier within its list: a CFNumber holding an unsigned 32-bit value.
#define EXPSharedListItemIDKey "id"
/// The name Finder shows for the item: a CFString (empty when the list has none).
#define EXPSharedListItemNameKey "name"
/// Where the item points: a CFURL. Absent when the item could not be resolved without mounting a volume
/// or asking the user (its volume is not mounted, or the target is gone).
#define EXPSharedListItemURLKey "url"
/// The item properties that were asked for and that the item has: a CFDictionary of name to value.
#define EXPSharedListItemPropertiesKey "properties"

/// Opens one of Finder's lists. Returns NULL when the system will not create it.
/// May be called on any thread.
EXPSharedListRef _Nullable EXPSharedListCreate(EXPSharedListKind kind);

/// Stops observing and closes the list. Call on the main thread (the change handler is delivered there).
void EXPSharedListDestroy(EXPSharedListRef list);

/// The list's seed: a number that is different after every change to the list. Cheap; any thread.
uint32_t EXPSharedListGetSeed(EXPSharedListRef list);

/// Copies the items the list currently shows, in order, as dictionaries with the keys above.
///
/// Each item is resolved with `kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes`:
/// no volume is mounted and no dialog can appear; an item that does not resolve simply has no URL.
/// `propertyNames` lists the item properties to copy into each dictionary's "properties".
/// `outSeed` receives the seed at which the items were read. Returns NULL when the list cannot be read.
/// May be called on any thread; it can take a moment (it talks to the system's list service).
CFArrayRef _Nullable EXPSharedListCopyItems(EXPSharedListRef list,
                                            CFArrayRef _Nullable propertyNames,
                                            uint32_t * _Nullable outSeed) CF_RETURNS_RETAINED;

/// Copies one property of the list itself (for example a "show hard disks" switch), or NULL when the list
/// has no such property. May be called on any thread.
CFTypeRef _Nullable EXPSharedListCopyProperty(EXPSharedListRef list, CFStringRef name) CF_RETURNS_RETAINED;

/// Sets, replaces or (with NULL) removes the block called after the list has changed.
///
/// The list is observed with `LSSharedFileListAddObserver` on the main run loop, as Finder observes it, so
/// the block runs on the main thread. Call this function on the main thread too.
void EXPSharedListSetChangeHandler(EXPSharedListRef list, void (EXP_SWIFT_SENDABLE ^ _Nullable handler)(void));

/// Where an added or moved item goes in its list.
typedef CF_ENUM(int32_t, EXPSharedListPlace) {
    /// Before every other item.
    EXPSharedListPlaceFirst = 0,
    /// After every other item.
    EXPSharedListPlaceLast = 1,
    /// Right after the item whose identifier is given with it.
    EXPSharedListPlaceAfterItem = 2,
};

/// Adds an item for `url` (a file URL) to the list at `place` (`afterID` counts for
/// `EXPSharedListPlaceAfterItem` only; an item that is not in the list any more puts the new one last).
/// `outID` receives the new item's identifier. Returns false when the system does not add it.
/// Talks to the system's list service: call it off the main thread.
bool EXPSharedListInsertURL(EXPSharedListRef list, CFURLRef url, EXPSharedListPlace place, uint32_t afterID,
                            uint32_t * _Nullable outID);

/// Takes the item with this identifier out of the list. The file or folder it stands for is not touched.
/// Returns false when the list has no such item or the system refuses. Call it off the main thread.
bool EXPSharedListRemoveItem(EXPSharedListRef list, uint32_t itemID);

/// Moves the item with this identifier to `place` in its list (see `EXPSharedListInsertURL`). Returns
/// false when the list has no such item (or no item `afterID`) or the system refuses. Call it off the main
/// thread.
bool EXPSharedListMoveItem(EXPSharedListRef list, uint32_t itemID, EXPSharedListPlace place, uint32_t afterID);

CF_ASSUME_NONNULL_END

#endif
