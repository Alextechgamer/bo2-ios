#import <UIKit/UIKit.h>
@interface BO2UNCServerBrowser : UITableViewController
@property(nonatomic,copy) void (^joinServer)(NSDictionary *server, NSString *playerName);
@end
