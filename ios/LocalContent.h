#import <Foundation/Foundation.h>

@protocol BO2LocalZombiesMap <NSObject>
- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error;
- (NSArray<NSString *> *)startCommands;
@end

// A package is one folder from Files. Only the named map and parsed game rules
// are passed to the local game. Retail validates the map's contents on load.
@interface BO2LocalContent : NSObject
@property(nonatomic,readonly,copy) NSString *mapName;
@property(nonatomic,readonly,copy) NSArray<NSString *> *rules;
@property(nonatomic,readonly,copy) NSData *zombiesPerk;
@property(nonatomic,readonly,strong) id<BO2LocalZombiesMap> zombiesMap;
@property(nonatomic,readonly) BOOL usesZombies;
+ (instancetype)zombiesMap:(id<BO2LocalZombiesMap>)map withPerk:(BO2LocalContent *)perk;
+ (instancetype)readZombiesScript:(NSURL *)file error:(NSError **)error;
+ (instancetype)readFolder:(NSURL *)folder error:(NSError **)error;
- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error;
@end
