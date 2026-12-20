#import "../LocalContent.h"
#include <assert.h>

@interface StubMap : NSObject <BO2LocalZombiesMap>
@end
@implementation StubMap
- (NSURL *)gameRootWithBase:(NSURL *)base error:(NSError **)error {return [base URLByAppendingPathComponent:@"fixture-root"];}
- (NSArray *)startCommands{return @[@"map zm_hijacked"];}
@end

int main(int argc,const char **argv) {
    @autoreleasepool {
        NSFileManager *fm=NSFileManager.defaultManager;
        NSURL *test=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSURL *folder=[test URLByAppendingPathComponent:@"custom"],*base=[test URLByAppendingPathComponent:@"base"];
        NSURL *all=[base URLByAppendingPathComponent:@"zone/all"],*players=[base URLByAppendingPathComponent:@"players"];
        for(NSURL *url in @[folder,all,players])assert([fm createDirectoryAtURL:url withIntermediateDirectories:YES attributes:nil error:nil]);
        NSURL *save=[players URLByAppendingPathComponent:@"save"];
        assert([@"keep" writeToURL:save atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        NSURL *rules=[folder URLByAppendingPathComponent:@"rules.cfg"];
        assert([@"// local rules\ngts   playerMaxHealth 30\ngts allowKillcam 0" writeToURL:rules atomically:YES encoding:NSUTF8StringEncoding error:nil]);
        NSError *error=nil;
        if(argc==2){
            NSURL *perk=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
            BO2LocalContent *zm=[BO2LocalContent readZombiesScript:perk error:&error];
            assert(zm.zombiesPerk.length==492 && !zm.mapName && !zm.rules);
            StubMap *map=[StubMap new];
            BO2LocalContent *both=[BO2LocalContent zombiesMap:map withPerk:zm];
            assert(both.usesZombies && both.zombiesMap==map && [both.zombiesPerk isEqual:zm.zombiesPerk]);
            assert([[[both gameRootWithBase:base error:&error] lastPathComponent] isEqual:@"fixture-root"]);
            assert([both.zombiesMap.startCommands.firstObject isEqual:@"map zm_hijacked"]);
            BO2LocalContent *mapOnly=[BO2LocalContent zombiesMap:map withPerk:nil];
            assert(mapOnly.usesZombies && !mapOnly.zombiesPerk && mapOnly.zombiesMap==map);
            NSMutableData *bad=[zm.zombiesPerk mutableCopy];
            ((char *)bad.mutableBytes)[70]^=1;
            NSURL *wrong=[test URLByAppendingPathComponent:@"different.gsc"];
            assert([bad writeToURL:wrong atomically:YES] && ![BO2LocalContent readZombiesScript:wrong error:&error]);
        }
        BO2LocalContent *pack=[BO2LocalContent readFolder:folder error:&error];
        assert(pack && !pack.mapName && pack.rules.count==2 && [pack.rules[0] isEqual:@"gts playerMaxHealth 30"]);
        NSURL *map=[folder URLByAppendingPathComponent:@"mp_example.ff"];
        NSMutableData *data=[NSMutableData dataWithLength:512];
        memcpy(data.mutableBytes,"TAff0100\x93\x00\x00\x00PHEEBs71",20);
        memcpy((char *)data.mutableBytes+24,"mp_example",10);
        assert([data writeToURL:map atomically:YES]);
        pack=[BO2LocalContent readFolder:folder error:&error];
        assert([pack.mapName isEqual:@"mp_example"] && pack.rules.count==2);
        NSURL *root=[pack gameRootWithBase:base error:&error];
        assert(root && ![fm fileExistsAtPath:[root URLByAppendingPathComponent:@"players/save"].path]);
        assert([[NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:@"zone/all/mp_example.ff"]] isEqual:data]);
        assert(![fm fileExistsAtPath:[all URLByAppendingPathComponent:@"mp_example.ff"].path]);
        assert([fm copyItemAtURL:map toURL:[all URLByAppendingPathComponent:@"mp_example.ff"] error:nil]);
        assert(![pack gameRootWithBase:base error:&error]);
        assert([[NSString stringWithContentsOfURL:save encoding:NSUTF8StringEncoding error:nil] isEqual:@"keep"]);
        ((char *)data.mutableBytes)[24]='x';
        assert([data writeToURL:map atomically:YES] && ![BO2LocalContent readFolder:folder error:&error]);
        memset((char *)data.mutableBytes+12,0,8);
        assert([data writeToURL:map atomically:YES] && ![BO2LocalContent readFolder:folder error:&error]);
        assert([fm removeItemAtURL:map error:nil]);
        for(NSString *invalid in @[@"gts playerMaxHealth 30;connect example",@"gts allowKillcam 2",@"exec unsafe.cfg",@"gts playerMaxHealth -1"]) {
            assert([invalid writeToURL:rules atomically:YES encoding:NSUTF8StringEncoding error:nil]);
            assert(![BO2LocalContent readFolder:folder error:&error]);
        }
        assert([fm removeItemAtURL:rules error:nil] && [fm createSymbolicLinkAtURL:rules withDestinationURL:save error:nil]);
        assert(![BO2LocalContent readFolder:folder error:&error]);
        assert([fm removeItemAtURL:test error:nil] && [fm removeItemAtURL:root error:nil]);
        puts("Local content import, isolation and rejection: PASS");
    }
}
