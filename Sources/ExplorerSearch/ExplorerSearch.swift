// ExplorerSearch: the Spotlight engine.
//
// Finder's search box runs MDQuery with query strings Finder builds itself. This module builds the same
// strings and runs the same engine, live. Nothing here has UI.
//
//   SpotlightRequest       what to search for: a raw query string, scopes, and whether Finder's two
//                          private options are stood in for by the public filter.
//   SpotlightQueries       Finder's query strings: typed text, name only, and the fragments criteria rows
//                          are built from. Every function says whether its string is Finder's own or our
//                          best reading.
//   CannedSearches         Finder's built-in searches (Recents, Shared), read from Finder's own files.
//   SavedSearch            a `.savedSearch` file read into a request, the original dictionary kept.
//   SpotlightQueryRunner   one request run live through MDQuery, results and changes delivered in batches.
//   PropertyListValue      property-list values in a form that can cross threads (saved-search files,
//                          attribute values of results).
//   MetadataAttributes     (internal) asking result objects themselves for their path and attributes.
//
// `SpotlightSource`, the `ItemSource` that turns results into `FileItem`s, is added when this module is
// joined with the folder-listing code: it is an adapter over `SpotlightQueryRunner`'s handler.
