#import "LocalContent.h"

@interface BO2HijackedMap : NSObject <BO2LocalZombiesMap>
+ (instancetype)mapFromFolder:(NSURL *)folder error:(NSError **)error;
- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error;
// Private decoded XFiles, valid while this imported map is retained.
- (NSURL *)decodedZoneNamed:(NSString *)zone;
- (NSArray<NSString *> *)startCommands;
@end
