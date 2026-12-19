#import <UIKit/UIKit.h>
@interface BO2UNCServerBrowser : UITableViewController
// pin is nil unless the server is private; then it is a validated 4-digit PIN, for this one join only.
@property(nonatomic,copy) void (^joinServer)(NSDictionary *server, NSString *playerName, NSString *pin);
// Find Match: a mode chosen from BO2UNCFindModes (a dictionary with "key" and "name"), the list rows the choice is made
// from, and the player name. Set together with joinServer; the list offers Find Match only when it is set.
@property(nonatomic,copy) void (^findMatch)(NSDictionary *mode, NSArray<NSDictionary *> *rows, NSString *playerName);
// When the game is already running its player name cannot change (it is read once at launch): the name is shown, not editable.
@property(nonatomic,copy) NSString *lockedName;
@property(nonatomic,copy) NSString *runningMode;
// Why the player is back at the list (a failed or cancelled join); shown above the list.
@property(nonatomic,copy) NSString *message;
@end
