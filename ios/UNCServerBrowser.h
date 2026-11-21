#import <UIKit/UIKit.h>
@interface BO2UNCServerBrowser : UITableViewController
// pin is nil unless the server is private; then it is a validated 4-digit PIN, for this one join only.
@property(nonatomic,copy) void (^joinServer)(NSDictionary *server, NSString *playerName, NSString *pin);
@end
