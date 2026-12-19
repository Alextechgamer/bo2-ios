// The Game Files screen: one sentence and the two ways to get the files (Download in the App, Copy from PC), as a full
// screen of buttons (touch and controller), like the Mods screen. FILES-099 replaced the file-check screen with it.
#import <UIKit/UIKit.h>
#import "GameFileImport.h"

NS_ASSUME_NONNULL_BEGIN

@interface BO2GameFilesController : UIViewController
@property(nonatomic) BOOL privateLibraryAvailable;
@property(nonatomic, copy) NSString *message;                       // one plain sentence
@property(nonatomic, copy, nullable) NSString *pendingMode;         // set: the screen watches the folder and the game starts as soon as the files are there
// Looks for the files (run on a background queue). Returns the choice; folder == nil means not usable yet.
@property(nonatomic, copy, nullable) BO2FilesChoice *(^probe)(void);
// Reported AFTER the screen is dismissed. action: "download" or "ready" (the files appeared while the screen was open).
@property(nonatomic, copy, nullable) void (^onAction)(NSString *action);
// FILES-107: the modes this build has. The screen lists every set of game files (Documents/GameFiles/<name>, the bundle)
// with one line per mode and per DLC pack; tapping a set chooses it (BO2RememberGameSet). When pendingMode is set and the
// chosen set has what it needs, the screen closes with "ready".
@property(nonatomic, copy, nullable) NSArray<NSString *> *modes;
- (void)chooseSetWithIdentifier:(NSString *)identifier;             // as a tap on its row (tests)
- (NSArray<UIButton *> *)screenButtons;
- (void)highlightButton:(UIButton *)button;
- (void)sampleY:(float)y confirm:(BOOL)confirm back:(BOOL)back;
- (void)showCopyHelp;                                               // what "Copy from PC" does
- (void)pollNow;                                                    // one look at the folder (the timer calls this)
@end

NS_ASSUME_NONNULL_END
