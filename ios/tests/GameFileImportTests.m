#import <Foundation/Foundation.h>
#import "GameFileImport.h"
#include <assert.h>
int main(void) { @autoreleasepool {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *root=[[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    [fm createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *error=nil;
    assert(!BO2ValidateImportFolder(root,&error) && error);
    NSURL *zone=[root URLByAppendingPathComponent:@"zone/english" isDirectory:YES];
    [fm createDirectoryAtURL:zone withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *ff=[zone URLByAppendingPathComponent:@"common_mp.ff"];
    [[NSData data] writeToURL:ff atomically:YES];
    assert(!BO2ValidateImportFolder(root,nil));
    [[@"fixture" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:ff atomically:YES];
    assert(BO2ValidateImportFolder(root,&error) && !error);
    [fm removeItemAtURL:ff error:nil];
    [fm createSymbolicLinkAtURL:ff withDestinationURL:[NSURL fileURLWithPath:@"/etc/hosts"] error:nil];
    assert(!BO2ValidateImportFolder(root,nil));
    [fm removeItemAtURL:root error:nil];
    puts("Game file import layout: PASS");
} return 0; }
