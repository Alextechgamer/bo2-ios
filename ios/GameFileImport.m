#import "GameFileImport.h"
#import "GameFileCheck.h"
#include <dirent.h>
#include <sys/stat.h>

@implementation BO2FilesCandidate
+ (instancetype)candidate:(BO2FilesSource)source folder:(NSURL *)folder {
    BO2FilesCandidate *c = BO2FilesCandidate.new;
    c.source = source; c.folder = folder;
    return c;
}
@end
@implementation BO2FilesChoice @end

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
        @"The game files are missing or incomplete."}];
    return NO;
}

NSURL *BO2DownloadFolder(void) {
    NSURL *support=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                                               appropriateForURL:nil create:NO error:nil];
    return [support URLByAppendingPathComponent:@"BO2GameFiles" isDirectory:YES];
}

NSArray<BO2FilesCandidate *> *BO2StandardCandidates(void) {
    NSMutableArray *list=[NSMutableArray array];
    NSURL *bundled=[NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Game" isDirectory:YES];
    if(bundled)[list addObject:[BO2FilesCandidate candidate:BO2FilesSourceBundle folder:bundled]];
    NSURL *documents=BO2ImportFolder(nil);
    if(documents)[list addObject:[BO2FilesCandidate candidate:BO2FilesSourceDocuments folder:documents]];
    NSURL *download=BO2DownloadFolder();
    if(download)[list addObject:[BO2FilesCandidate candidate:BO2FilesSourceDownload folder:download]];
    return list;
}

double BO2GameFilesSettleSeconds = 10;

#pragma mark Settling

// The newest modification time anywhere in the folder (links are not followed). A copy in progress keeps changing it.
static double NewestChange(NSString *path, int depth, NSUInteger *budget) {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return 0;
    double newest = (double)st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9;
    if (!S_ISDIR(st.st_mode) || depth > 12) return newest;
    DIR *dir = opendir(path.fileSystemRepresentation);
    if (!dir) return newest;
    struct dirent *entry;
    while ((entry = readdir(dir)) && *budget > 0) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        --*budget;
        double t = NewestChange([path stringByAppendingPathComponent:@(entry->d_name)], depth + 1, budget);
        if (t > newest) newest = t;
    }
    closedir(dir);
    return newest;
}
// When the checker last renamed or moved something itself (INTEG-099): its own repair must not look like a copy in progress,
// or a nested PC copy would wait out the settle time after its own fix. A later change by a copy is newer and still counts.
static BOOL StillChanging(NSURL *folder) {
    if (BO2GameFilesSettleSeconds <= 0) return NO;
    NSUInteger budget = 200000;
    const double newest = NewestChange(folder.path, 0, &budget);
    return [NSDate date].timeIntervalSince1970 - newest < BO2GameFilesSettleSeconds;
}

#pragma mark Fix-ups

// The layout problems a person can make while copying, repaired without a question: renames and moves inside the
// folder only (the checker never replaces or deletes). A fix can reveal the next one (a nested folder with the wrong
// letter case), so it repeats a few times and stops as soon as nothing changes.
static NSUInteger FixLayout(NSURL *folder, NSDictionary *catalog) {
    NSUInteger total=0;
    for(int round=0;round<4;++round){
        BO2GameFileCheck *check=[[BO2GameFileCheck alloc] initWithFolder:folder catalog:catalog modes:nil];
        NSArray<BO2LayoutIssue *> *issues=[check layoutIssues];
        BOOL fixable=NO;
        for(BO2LayoutIssue *issue in issues)if(issue.fixable)fixable=YES;
        if(!fixable)break;
        NSError *failure=nil;
        NSUInteger moved=[check applyLayoutFixes:issues error:&failure];
        total+=moved;
        if(failure)fprintf(stderr,"[game-files] fix stopped: %s\n",failure.localizedDescription.UTF8String);
        if(failure||!moved)break;
    }
    if(total)fprintf(stderr,"[game-files] fixed the layout of %s: %lu item(s) moved or renamed\n",folder.path.UTF8String,(unsigned long)total);
    return total;
}

#pragma mark Choosing

static BOOL IsDirectory(NSURL *url) {
    BOOL directory=NO;
    return [NSFileManager.defaultManager fileExistsAtPath:url.path isDirectory:&directory] && directory;
}

// Blocks only on a needed file that is missing, empty or unreadable. Another size or checksum does not block.
static BOOL BlocksStart(BO2FileProblem *problem) {
    if(problem.optional)return NO;
    switch(problem.kind){
        case BO2FileMissing: case BO2FileEmpty: case BO2FileUnreadable: return YES;
        case BO2FileWrongSize: return problem.actualSize==0;
        case BO2FileDamaged: return NO;
    }
    return NO;
}

// Is this folder usable for one of the modes? `present` receives the size of the needed files found.
static BOOL Usable(NSURL *folder, NSArray<NSString *> *modes, NSDictionary *catalog, unsigned long long *present) {
    if(!IsDirectory(folder))return NO;
    if(catalog){
        BO2GameFileCheck *check=[[BO2GameFileCheck alloc] initWithFolder:folder catalog:catalog modes:modes];
        BO2CheckReport *report=[check checkNowSizesOnly];
        if(report.catalogOK){
            if(present)*present=report.presentBytes;
            if(report.filesNotChecked)return NO;   // an unfixable layout problem: nothing could be looked at
            BOOL known=NO;
            for(BO2ModeResult *result in report.modes){
                if(result.fileCount==0)continue;   // a mode the list does not know
                known=YES;
                BOOL blocked=NO;
                for(BO2FileProblem *problem in result.problems)if(BlocksStart(problem)){blocked=YES;break;}
                if(!blocked)return YES;
            }
            if(known)return NO;
        }
    }
    return BO2ValidateImportFolder(folder,nil);
}

static NSString *ModeWords(NSString *mode) {
    NSDictionary *names=@{@"sps":@"Campaign",@"mps":@"Multiplayer",@"zms":@"Zombies"};
    return names[mode];
}

BO2FilesChoice *BO2ChooseGameFiles(NSArray<BO2FilesCandidate *> *candidates, NSString *mode,
                                   BO2FilesSource preferred, NSDictionary *catalog) {
    BO2FilesChoice *choice=BO2FilesChoice.new;
    NSArray<NSString *> *modes=mode.length?@[mode]:@[@"sps",@"mps",@"zms"];
    NSMutableArray<BO2FilesCandidate *> *ordered=[NSMutableArray array];
    for(BO2FilesCandidate *c in candidates)if(c.source==BO2FilesSourceBundle)[ordered addObject:c];
    for(BO2FilesCandidate *c in candidates)if(c.source!=BO2FilesSourceBundle && c.source==preferred)[ordered addObject:c];
    for(BO2FilesCandidate *c in candidates)if(c.source!=BO2FilesSourceBundle && c.source!=preferred)[ordered addObject:c];
    for(BO2FilesCandidate *c in ordered){
        if(c.source==BO2FilesSourceBundle){
            if(!IsDirectory(c.folder))continue;
            choice.folder=c.folder;choice.source=c.source;return choice;   // shipped with the build: used as it is
        }
        if(c.source==BO2FilesSourceDocuments && IsDirectory(c.folder)){
            if(StillChanging(c.folder)){choice.stillChanging=YES;continue;}   // a copy is running: touch nothing, use nothing
            choice.fixedItems+=FixLayout(c.folder,catalog);
        }
        unsigned long long present=0;
        if(Usable(c.folder,modes,catalog,&present)){
            choice.folder=c.folder;choice.source=c.source;choice.presentBytes=present;return choice;
        }
    }
    NSString *words=ModeWords(mode);
    choice.problem=words?[NSString stringWithFormat:@"The game files for %@ are missing or incomplete.",words]
                        :@"The game files are missing or incomplete.";
    return choice;
}

static NSDictionary *AppCatalog(void) {
    static NSDictionary *catalog;
    static dispatch_once_t once;
    dispatch_once(&once,^{ catalog=[BO2GameFileCheck bundledCatalog:nil]; });
    return catalog;
}

static NSString *const kLastSource=@"BO2GameFilesLastSource";

void BO2PreferPCGameFiles(void) {
    [NSUserDefaults.standardUserDefaults setInteger:BO2FilesSourceDocuments forKey:kLastSource];
}

static BO2FilesChoice *ChooseApp(NSString *mode,BOOL remember) {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    BO2FilesSource preferred=(BO2FilesSource)[defaults integerForKey:kLastSource];
    if(![defaults objectForKey:kLastSource]){
        // Nothing remembered yet (an update of an older build): keep the source that build used, so saves and settings stay where they were.
        preferred=[defaults boolForKey:@"BO2UseImportedFiles"]?BO2FilesSourceDocuments:BO2FilesSourceDownload;
    }
    BO2FilesChoice *choice=BO2ChooseGameFiles(BO2StandardCandidates(),mode,preferred,AppCatalog());
    if(remember && choice.folder && choice.source!=preferred)[NSUserDefaults.standardUserDefaults setInteger:choice.source forKey:kLastSource];
    return choice;
}

BO2FilesChoice *BO2ChooseAppGameFiles(NSString *mode) { return ChooseApp(mode,YES); }

NSArray<NSString *> *BO2ReadyModes(NSArray<NSString *> *modes) {
    NSMutableArray *ready=[NSMutableArray array];
    for(NSString *mode in modes)if(ChooseApp(mode,NO).folder)[ready addObject:mode];
    return ready;
}
