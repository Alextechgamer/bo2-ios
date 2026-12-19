#pragma once
#import <Foundation/Foundation.h>

static inline BOOL BO2MapFilePresent(NSString *root, NSString *mapName, NSString *mode) {
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789_"];
    NSString *prefix = [mode isEqual:@"mp"] ? @"mp_" : [mode isEqual:@"zm"] ? @"zm_" : nil;
    if(!root.length || !prefix || ![mapName hasPrefix:prefix] || mapName.length <= prefix.length || mapName.length>63 ||
       [mapName rangeOfCharacterFromSet:allowed.invertedSet].location!=NSNotFound)return NO;
    NSFileManager *files=NSFileManager.defaultManager;
    // The game folder the app runs from holds links to the installed folders. Listing a link fails, so follow it first.
    NSURL *zone=[[[NSURL fileURLWithPath:root isDirectory:YES] URLByAppendingPathComponent:@"zone" isDirectory:YES]
        URLByResolvingSymlinksInPath];
    NSMutableArray<NSURL *> *folders=[NSMutableArray arrayWithObject:zone];
    NSArray<NSURL *> *children=[files contentsOfDirectoryAtURL:zone includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    for(NSURL *child in children) {
        NSNumber *directory=nil;[child getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
        if(directory.boolValue && folders.count<64)[folders addObject:child];
    }
    for(NSURL *folder in folders) {
        NSURL *file=[folder URLByAppendingPathComponent:[mapName stringByAppendingString:@".ff"]];
        NSDictionary *attributes=[files attributesOfItemAtPath:file.path error:nil];
        if([attributes[NSFileType] isEqual:NSFileTypeRegular] && [attributes[NSFileSize] unsignedLongLongValue]>0)return YES;
    }
    return NO;
}

// Pack 4 maps to app 219091 in Multiplayer. Installation is local to iOS;
// a Mac Steam receipt may list no installed DLC. Ownership remains required.
static inline BOOL BO2NuketownMPInstalled(NSString *root, BOOL ownsContent) {
    return ownsContent && BO2MapFilePresent(root,@"mp_nuketown_2020",@"mp");
}
