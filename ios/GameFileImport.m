#import "GameFileImport.h"

NSURL *BO2ImportFolder(NSError **error) {
    NSFileManager *files=NSFileManager.defaultManager;
    NSURL *documents=[files URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:error];
    if(!documents)return nil;
    NSURL *folder=[documents URLByAppendingPathComponent:@"GameFiles" isDirectory:YES];
    if(![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error])return nil;
    [folder setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    return folder;
}

BOOL BO2ValidateImportFolder(NSURL *folder, NSError **error) {
    if(error)*error=nil;
    NSFileManager *files=NSFileManager.defaultManager;
    NSURL *zone=[folder URLByAppendingPathComponent:@"zone" isDirectory:YES];
    NSString *type=[files attributesOfItemAtPath:zone.path error:nil][NSFileType];
    NSString *rootType=[files attributesOfItemAtPath:folder.path error:nil][NSFileType];
    if([rootType isEqual:NSFileTypeDirectory] && [type isEqual:NSFileTypeDirectory]) {
        // A layout check, not an integrity/ownership claim. Assets are used in place.
        NSDirectoryEnumerator *entries=[files enumeratorAtURL:zone includingPropertiesForKeys:@[NSURLIsRegularFileKey,NSURLFileSizeKey,NSURLIsSymbolicLinkKey]
            options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:^BOOL(NSURL *url,NSError *failure){return NO;}];
        NSUInteger count=0;
        for(NSURL *entry in entries) {
            if(++count>20000)break;
            NSDictionary *values=[entry resourceValuesForKeys:@[NSURLIsRegularFileKey,NSURLFileSizeKey,NSURLIsSymbolicLinkKey] error:nil];
            if([values[NSURLIsSymbolicLinkKey] boolValue]){[entries skipDescendants];continue;}
            if([entry.pathExtension.lowercaseString isEqual:@"ff"] && [values[NSURLIsRegularFileKey] boolValue] &&
               [values[NSURLFileSizeKey] unsignedLongLongValue]>0)return YES;
        }
    }
    if(error)*error=[NSError errorWithDomain:@"BO2Import" code:1 userInfo:@{NSLocalizedDescriptionKey:
        @"Copy your extracted Black Ops II game files into Files → On My iPhone → BlackOpsII → GameFiles. The zone folder must be directly inside GameFiles and contain .ff files. ZIP files must be extracted first."}];
    return NO;
}
