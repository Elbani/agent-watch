#import <Foundation/Foundation.h>

/// Reports when macOS starts or stops restricting the menu bar, which menu bar hiders cause and
/// which also stops Live Activities from being drawn. Uses an undocumented system class; if it's
/// missing, this does nothing. The handler runs on the main queue, first with the current state.
void MenuBarRestrictionObserve(void (^_Nonnull handler)(BOOL restricted));
