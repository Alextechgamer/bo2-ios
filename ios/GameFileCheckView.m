#import "GameFileCheckView.h"
#import "GameFileCheck.h"
#import <GameController/GameController.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "GameFileSets.h"

static UIColor *FCOrange(void) { return [UIColor colorWithRed:1 green:0.50 blue:0.12 alpha:1]; }
static UIFont *FCFont(CGFloat size) { return [UIFont fontWithName:@"AvenirNextCondensed-Heavy" size:size] ?: [UIFont boldSystemFontOfSize:size]; }
static UIButtonConfiguration *FCChipLook(NSString *title, NSString *subtitle, NSString *symbol) {
    UIButtonConfiguration *look = UIButtonConfiguration.filledButtonConfiguration;
    look.title = title;
    look.subtitle = subtitle;
    look.image = symbol ? [UIImage systemImageNamed:symbol] : nil;
    look.imagePadding = 12;
    look.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold];
    look.baseBackgroundColor = [UIColor colorWithWhite:0.13 alpha:1];
    look.baseForegroundColor = [UIColor colorWithWhite:1 alpha:0.92];
    look.background.cornerRadius = 12;
    look.contentInsets = NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    look.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    look.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
        return result;
    };
    look.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *attributes) {
        NSMutableDictionary *result = [attributes mutableCopy];
        result[NSFontAttributeName] = [UIFont systemFontOfSize:13];
        result[NSForegroundColorAttributeName] = [UIColor colorWithWhite:1 alpha:0.65];
        return result;
    };
    return look;
}

@interface BO2GameFilesController () <UIDocumentPickerDelegate>
@end

@implementation BO2GameFilesController {
    UIScrollView *_scroll;
    UIStackView *_list;
    UIButton *_download, *_copy, *_openFiles, *_close, *_library, *_verify, *_refresh, *_importAddOn;
    UILabel *_help, *_waiting, *_setsHeading;
    UIStackView *_setRows;
    NSArray<UIButton *> *_setButtons;
    NSArray<BO2GameSetStatus *> *_statuses;
    NSMutableArray<UIButton *> *_buttons;
    NSTimer *_pollTimer, *_padTimer;
    BOOL _probing, _finished, _havePrevious;
    BOOL _importing;
    BO2AddOnKind _addOnKind;
    BO2GameSet *_addOnSet;
    unsigned long long _previousBytes;
    NSInteger _padDirection;
    BOOL _padConfirm, _padBack, _padArmed;
}

- (UIButton *)buttonTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol identifier:(NSString *)identifier action:(void (^)(void))action {
    UIButton *button = [UIButton buttonWithConfiguration:FCChipLook(title, subtitle, symbol) primaryAction:nil];
    button.configurationUpdateHandler = ^(UIButton *sender) {
        UIButtonConfiguration *config = sender.configuration;
        BOOL active = sender.selected || sender.highlighted;
        config.background.backgroundColor = active ? [FCOrange() colorWithAlphaComponent:0.30] : [UIColor colorWithWhite:0.13 alpha:1];
        config.background.strokeWidth = active ? 2 : 0;
        config.background.strokeColor = FCOrange();
        sender.configuration = config;
    };
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    button.accessibilityIdentifier = identifier;
    [button addTarget:self action:@selector(touchedButton:) forControlEvents:UIControlEventTouchDown];
    [button addAction:[UIAction actionWithHandler:^(UIAction *a) { action(); }] forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return button;
}
- (void)touchedButton:(UIButton *)button { [self highlightButton:button]; }
- (UILabel *)labelText:(NSString *)text font:(UIFont *)font alpha:(CGFloat)alpha {
    UILabel *label = [UILabel new];
    label.text = text; label.font = font; label.textColor = [UIColor colorWithWhite:1 alpha:alpha]; label.numberOfLines = 0;
    return label;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.045 blue:0.055 alpha:1];
    _scroll = [UIScrollView new];
    _scroll.translatesAutoresizingMaskIntoConstraints = NO;
    _scroll.alwaysBounceVertical = YES;
    [self.view addSubview:_scroll];
    _list = [UIStackView new];
    _list.axis = UILayoutConstraintAxisVertical; _list.spacing = 12;
    _list.translatesAutoresizingMaskIntoConstraints = NO;
    [_scroll addSubview:_list];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:safe.topAnchor], [_scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_list.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:20],
        [_list.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [_list.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:12],
        [_list.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [_list.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-40]]];

    UILabel *heading = [UILabel new];
    heading.attributedText = [[NSAttributedString alloc] initWithString:@"GAME FILES" attributes:@{
        NSKernAttributeName:@1, NSForegroundColorAttributeName:UIColor.whiteColor, NSFontAttributeName:FCFont(30)}];
    [_list addArrangedSubview:heading];
    UILabel *message = [self labelText:self.message ?: @"" font:[UIFont systemFontOfSize:16 weight:UIFontWeightMedium] alpha:0.95];
    message.accessibilityIdentifier = @"gamefiles-message";
    [_list addArrangedSubview:message];

    _setsHeading = [self labelText:@"Looking at the game files on this iPhone..." font:[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold] alpha:0.75];
    _setsHeading.accessibilityIdentifier = @"gamefiles-sets-heading";
    [_list addArrangedSubview:_setsHeading];
    _setRows = [UIStackView new];
    _setRows.axis = UILayoutConstraintAxisVertical; _setRows.spacing = 8;
    [_list addArrangedSubview:_setRows];
    _setButtons = @[];
    [self loadSets];

    __weak typeof(self) weak = self;
    _download = [self buttonTitle:@"Download in the App" subtitle:@"Steam sends the files straight to this iPhone" symbol:@"arrow.down.circle"
        identifier:@"gamefiles-download" action:^{ [weak finish:@"download"]; }];
    _copy = [self buttonTitle:@"Copy from PC" subtitle:@"Use the copy of the game that is already on your computer" symbol:@"desktopcomputer"
        identifier:@"gamefiles-copy" action:^{ [weak showCopyHelp]; }];
    [_list addArrangedSubview:_download];
    if (self.privateLibraryAvailable) {
        _library = [self buttonTitle:@"Private Library" subtitle:nil symbol:@"externaldrive"
            identifier:@"gamefiles-library" action:^{ [weak finish:@"library"]; }];
        [_list addArrangedSubview:_library];
    }
    [_list addArrangedSubview:_copy];
    if (!self.pendingMode.length) {
        _importAddOn = [self buttonTitle:@"Import Mod or Custom Map" subtitle:@"Choose an extracted fastfile folder"
            symbol:@"folder.badge.plus" identifier:@"gamefiles-import-addon" action:^{ [weak chooseAddOnKind]; }];
        [_list addArrangedSubview:_importAddOn];
    }
    _verify = [self buttonTitle:@"Verify Selected Set" subtitle:@"Check individual files against the catalog" symbol:@"checkmark.circle"
        identifier:@"gamefiles-verify" action:^{ [weak verifySet]; }];
    [_list addArrangedSubview:_verify];
    _refresh = [self buttonTitle:@"Refresh Sets" subtitle:nil symbol:@"arrow.clockwise"
        identifier:@"gamefiles-refresh" action:^{ [weak loadSets]; }];
    [_list addArrangedSubview:_refresh];

    _help = [self labelText:@"On your PC, open Apple Devices (or iTunes), choose your iPhone, then Files > BlackOpsII, and copy your Black Ops II game folder into GameFiles. You can also copy it to a USB drive or a network share and move it into BlackOpsII > GameFiles in the Files app.\n\nCopy the whole game folder: it becomes one set here, next to the Steam download (GameFiles > Steam). Any folder name and letter case works, except \"Steam\", which is the name of the Steam download. Extra files from other PC tools are left alone and never used."
        font:[UIFont systemFontOfSize:14] alpha:0.8];
    _help.accessibilityIdentifier = @"gamefiles-copy-help";
    _help.hidden = YES;
    [_list addArrangedSubview:_help];
    _waiting = [self labelText:self.pendingMode.length ? @"Waiting for the files. The game starts by itself when they are all there." : @"" font:[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold] alpha:0.9];
    _waiting.accessibilityIdentifier = @"gamefiles-waiting";
    _waiting.hidden = YES;
    [_list addArrangedSubview:_waiting];
    _openFiles = [self buttonTitle:@"Open the Files App" subtitle:nil symbol:@"folder"
        identifier:@"gamefiles-open-files" action:^{ [weak openFilesApp]; }];
    _openFiles.hidden = YES;
    [_list addArrangedSubview:_openFiles];
    _close = [self buttonTitle:@"Close" subtitle:nil symbol:@"xmark" identifier:@"gamefiles-close" action:^{ [weak close]; }];
    [_list addArrangedSubview:_close];
    [self updateButtons];
}

#pragma mark Sets of game files (FILES-107)

// Statuses are worked out on a background queue (a size check of every set), then one row per set is shown.
- (void)loadSets {
    if (_probing || _finished) return;
    NSArray<NSString *> *modes = self.modes.count ? self.modes : @[@"sps", @"mps", @"zms"];
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<BO2GameSetStatus *> *statuses = BO2GameSetStatuses(modes);
        dispatch_async(dispatch_get_main_queue(), ^{ [weak showSets:statuses]; });
    });
}
- (NSString *)linesForStatus:(BO2GameSetStatus *)status {
    NSByteCountFormatter *f = NSByteCountFormatter.new;
    f.countStyle = NSByteCountFormatterCountStyleFile;
    NSMutableArray *lines = [NSMutableArray arrayWithObject:[f stringFromByteCount:(long long)status.totalBytes]];
    if (status.stillChanging) [lines addObject:@"Still copying. Looked at again in a moment."];
    for (BO2GameSetModeStatus *m in status.modes) [lines addObject:m.line];
    [lines addObjectsFromArray:status.dlcLines];
    if (status.modes.count && status.set.kind != BO2GameSetBundled) [lines addObject:[@"Language checked: " stringByAppendingString:status.language]];
    return [lines componentsJoinedByString:@"\n"];
}
- (void)showSets:(NSArray<BO2GameSetStatus *> *)statuses {
    _statuses = statuses;
    for (UIView *v in _setRows.arrangedSubviews) { [_setRows removeArrangedSubview:v]; [v removeFromSuperview]; }
    NSString *chosen = BO2RememberedGameSet();
    NSMutableArray *buttons = [NSMutableArray array];
    __weak typeof(self) weak = self;
    for (BO2GameSetStatus *status in statuses) {
        NSString *identifier = status.set.identifier;
        BOOL mine = [identifier isEqualToString:chosen];
        UIButton *row = [self buttonTitle:status.set.title subtitle:[self linesForStatus:status]
            symbol:mine ? @"checkmark.circle.fill" : @"circle" identifier:[@"gamefiles-set-" stringByAppendingString:identifier]
            action:^{ [weak chooseSetWithIdentifier:identifier]; }];
        row.accessibilityValue = mine ? @"chosen" : @"";
        [_setRows addArrangedSubview:row];
        [buttons addObject:row];
    }
    _setButtons = buttons;
    _setsHeading.text = statuses.count
        ? @"Game files on this iPhone. Tap a set to use it. Saves and settings stay the same whichever set you use."
        : @"No game files on this iPhone yet. Each set is one folder in Files > BlackOpsII > GameFiles.";
    UIButton *selected = nil;
    for (UIButton *b in _buttons) if (b.selected) selected = b;
    [self updateButtons];
    if (selected) [self highlightButton:selected];
    for (BO2GameSetStatus *status in statuses) {
        fprintf(stderr, "[files] set %s%s:", status.set.identifier.UTF8String, [status.set.identifier isEqualToString:chosen] ? " (chosen)" : "");
        for (BO2GameSetModeStatus *m in status.modes) fprintf(stderr, " %s=%s", m.mode.UTF8String, m.usable ? "ok" : "missing");
        fprintf(stderr, " dlc=%lu\n", (unsigned long)status.dlcLines.count);
    }
}
- (void)chooseSetWithIdentifier:(NSString *)identifier {
    BO2GameSetStatus *status = nil;
    for (BO2GameSetStatus *s in _statuses) if ([s.set.identifier isEqualToString:identifier]) status = s;
    if (!status) return;
    BO2RememberGameSet(identifier);
    BO2GameSetModeStatus *wanted = self.pendingMode.length ? [status statusForMode:self.pendingMode] : nil;
    if (wanted.usable) { [self finish:@"ready"]; return; }
    if (wanted) _waiting.text = [NSString stringWithFormat:@"%@ chosen. %@.", status.set.title, wanted.line];
    _waiting.hidden = !wanted;
    [self showSets:_statuses];
}

- (void)updateButtons {
    _buttons = [NSMutableArray arrayWithArray:_setButtons];
    [_buttons addObject:_download];
    if (_library) [_buttons addObject:_library];
    [_buttons addObject:_copy];
    if (_importAddOn) [_buttons addObject:_importAddOn];
    [_buttons addObjectsFromArray:@[_verify, _refresh]];
    if (!_openFiles.hidden) [_buttons addObject:_openFiles];
    [_buttons addObject:_close];
    BOOL any = NO;
    for (UIButton *b in _buttons) if (b.selected) any = YES;
    if (!any) [self highlightButton:self.pendingMode.length ? _download : _close];   // opened from the chip with files in place: a stray A press only closes
}

- (void)showCopyHelp {
    _help.hidden = NO;
    _openFiles.hidden = NO;
    _waiting.hidden = self.pendingMode.length == 0;
    [self updateButtons];
    [self highlightButton:_copy];
    [self.view layoutIfNeeded];
    [_scroll scrollRectToVisible:[_help convertRect:_help.bounds toView:_scroll] animated:NO];
}

- (void)openFilesApp {
    NSURL *folder = BO2ImportFolder(nil);
    NSString *base = @"shareddocuments://";
    NSURL *deep = folder ? [NSURL URLWithString:[base stringByAppendingString:[folder.path stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet]]] : nil;
    NSURL *plain = [NSURL URLWithString:base];
    [UIApplication.sharedApplication openURL:deep ?: plain options:@{} completionHandler:^(BOOL ok) {
        if (!ok && deep) [UIApplication.sharedApplication openURL:plain options:@{} completionHandler:nil];
    }];
}

- (BO2GameSetStatus *)selectedSetStatus {
    NSString *selected = BO2RememberedGameSet();
    for (BO2GameSetStatus *status in _statuses)
        if ([status.set.identifier isEqualToString:selected]) return status;
    return _statuses.count == 1 ? _statuses.firstObject : nil;
}

- (void)chooseAddOnKind {
    if (_probing || _importing || _finished || self.presentedViewController) return;
    BO2GameSetStatus *entry = [self selectedSetStatus];
    if (!entry || entry.set.kind == BO2GameSetBundled || entry.stillChanging) {
        _waiting.text = @"Choose a writable game-file set and wait for any copy to finish.";
        _waiting.hidden = NO;
        [self showAddOnStatus];
        return;
    }
    UIAlertController *kind = [UIAlertController alertControllerWithTitle:@"Import Mod or Custom Map"
        message:[NSString stringWithFormat:@"Import into %@. The game verifies fastfiles when it loads them.", entry.set.title]
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weak = self;
    [kind addAction:[UIAlertAction actionWithTitle:@"Mod Folder" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weak pickAddOn:BO2AddOnMod forSet:entry.set];
    }]];
    [kind addAction:[UIAlertAction actionWithTitle:@"Custom Map Folder" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weak pickAddOn:BO2AddOnMap forSet:entry.set];
    }]];
    [kind addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:kind animated:YES completion:nil];
}

- (void)pickAddOn:(BO2AddOnKind)kind forSet:(BO2GameSet *)set {
    _addOnKind = kind;
    _addOnSet = set;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)showAddOnStatus {
    [self.view layoutIfNeeded];
    [_scroll scrollRectToVisible:[_waiting convertRect:_waiting.bounds toView:_scroll] animated:NO];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    _addOnSet = nil;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    BO2GameSet *set = _addOnSet;
    BO2AddOnKind kind = _addOnKind;
    NSURL *url = urls.firstObject;
    _addOnSet = nil;
    if (!url || !set || _importing || _finished) return;
    _importing = YES;
    for (UIButton *button in _buttons) button.enabled = NO;
    _waiting.text = @"Importing fastfiles…";
    _waiting.hidden = NO;
    [self showAddOnStatus];
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        NSError *coordinationError = nil;
        __block NSError *importError = nil;
        __block BOOL imported = NO;
        [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges
            error:&coordinationError byAccessor:^(NSURL *readable) {
                NSError *error = nil;
                imported = BO2ImportAddOnFolder(readable, set, kind, &error);
                importError = error;
            }];
        if (scoped) [url stopAccessingSecurityScopedResource];
        dispatch_async(dispatch_get_main_queue(), ^{
            BO2GameFilesController *self = weak;
            if (!self) return;
            self->_importing = NO;
            for (UIButton *button in self->_buttons) button.enabled = YES;
            self->_waiting.text = imported ? @"Package copied. The game decides whether it can load it."
                : ((importError ?: coordinationError).localizedDescription ?: @"The package could not be imported.");
            [self showAddOnStatus];
        });
    });
}

- (void)verifySet {
    if (_probing) return;
    BO2GameSetStatus *entry = [self selectedSetStatus];
    if (!entry || entry.stillChanging) {
        _waiting.text = entry ? @"Wait for the copy to finish before verifying it." : @"Choose a game-file set to verify.";
        _waiting.hidden = NO;
        return;
    }
    _probing = YES;
    _verify.enabled = NO;
    _waiting.text = @"Checking individual files…";
    _waiting.hidden = NO;
    BO2GameFileCheck *check = [[BO2GameFileCheck alloc] initWithFolder:entry.set.folder
        catalog:[BO2GameFileCheck bundledCatalog:nil] modes:self.modes];
    __weak typeof(self) weakSelf = self;
    [check startWithProgress:nil completion:^(BO2CheckReport *report) {
        BO2GameFilesController *self = weakSelf;
        if (!self) return;
        self->_probing = NO;
        self->_verify.enabled = YES;
        NSMutableArray *lines = [NSMutableArray array];
        if (report.catalogError) [lines addObject:report.catalogError];
        for (BO2LayoutIssue *issue in report.layoutIssues) [lines addObject:issue.summary];
        NSUInteger count = MIN(report.problems.count, 12);
        for (BO2FileProblem *problem in [report.problems subarrayWithRange:NSMakeRange(0,count)]) {
            [lines addObject:[NSString stringWithFormat:@"%@ — %@", problem.path, problem.text]];
        }
        if (report.problems.count > count) [lines addObject:[NSString stringWithFormat:@"%lu more file problems.",
            (unsigned long)(report.problems.count-count)]];
        if (report.checksumsChecked && !report.problems.count) [lines addObject:@"The selected set passed the file check."];
        self->_waiting.text = lines.count ? [lines componentsJoinedByString:@"\n"] : @"No files could be verified.";
        self->_waiting.hidden = NO;
    }];
}

#pragma mark Watching the folder

// Every look runs on a background queue. The game starts when the files are usable and their size stayed the same since the
// look before: a copy that is still running keeps growing, so it never matches twice.
- (void)pollNow {
    if (!self.pendingMode.length || !self.probe || _probing || _finished || self.presentedViewController) return;
    _probing = YES;
    BO2FilesChoice *(^probe)(void) = self.probe;
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BO2FilesChoice *choice = probe();
        dispatch_async(dispatch_get_main_queue(), ^{
            BO2GameFilesController *me = weak;
            if (!me) return;
            me->_probing = NO;
            if (me->_finished) return;
            if (!choice.folder) { me->_havePrevious = NO; return; }
            if (me->_havePrevious && me->_previousBytes == choice.presentBytes) [me finish:@"ready"];
            else { me->_havePrevious = YES; me->_previousBytes = choice.presentBytes; }
        });
    });
}
- (void)appBecameActive:(NSNotification *)note { _havePrevious = NO; [self pollNow]; }

#pragma mark Actions

- (void)close { [self finish:@"close"]; }
- (void)finish:(NSString *)action {
    if (_finished || _importing) return;
    _finished = YES;
    void (^report)(NSString *) = self.onAction;
    [self dismissViewControllerAnimated:YES completion:^{ if (report) report(action); }];
}

#pragma mark Controller

- (NSArray<UIButton *> *)screenButtons { return [_buttons copy]; }
- (void)highlightButton:(UIButton *)button {
    for (UIButton *b in _buttons) b.selected = b == button;
    if (button.window) [_scroll scrollRectToVisible:[button convertRect:button.bounds toView:_scroll] animated:NO];
}
// The same stick/D-pad rule as the launcher and the Mods screen: a press moves one row, A presses the highlighted button, B closes.
- (void)sampleY:(float)y confirm:(BOOL)confirm back:(BOOL)back {
    NSInteger direction = y > 0.55f ? -1 : y < -0.55f ? 1 : 0;
    if (!_padArmed) {
        _padArmed = direction == 0 && !confirm && !back;
        _padDirection = 0; _padConfirm = NO; _padBack = NO;
        return;
    }
    if (!direction && fabsf(y) > 0.30f) direction = _padDirection;
    NSArray<UIButton *> *rows = _buttons;
    if (!rows.count) return;
    NSInteger index = 0;
    for (UIButton *row in rows) if (row.selected) { index = [rows indexOfObject:row]; break; }
    if (direction && direction != _padDirection) index = MAX(0, MIN((NSInteger)rows.count - 1, index + direction));
    UIButton *row = rows[index];
    if (!row.selected) [self highlightButton:row];
    BOOL activate = confirm && !_padConfirm, closeNow = back && !_padBack;
    _padDirection = direction; _padConfirm = confirm; _padBack = back;
    if (closeNow) [self close];
    else if (activate) [row sendActionsForControlEvents:UIControlEventTouchUpInside];
}
- (void)pollPad {
    if (!self.view.window || self.presentedViewController || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) { _padArmed = NO; return; }
    GCController *pad = GCController.current ?: GCController.controllers.firstObject;
    if (!pad) return;
    GCExtendedGamepad *extended = pad.extendedGamepad;
    GCMicroGamepad *micro = pad.microGamepad;
    float y = extended ? extended.dpad.yAxis.value : micro.dpad.yAxis.value;
    if (extended && fabsf(y) < 0.30f) y = extended.leftThumbstick.yAxis.value;
    [self sampleY:y confirm:extended ? extended.buttonA.pressed : micro.buttonA.pressed back:extended ? extended.buttonB.pressed : micro.buttonX.pressed];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    __weak typeof(self) weak = self;
    if (!_padTimer) _padTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *timer) { [weak pollPad]; }];
    if (!_pollTimer && self.pendingMode.length) {
        _pollTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *timer) { [weak pollNow]; }];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
        [self pollNow];
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_padTimer invalidate]; _padTimer = nil;
    if (self.isBeingDismissed || self.isMovingFromParentViewController) {
        _finished = YES;
        [_pollTimer invalidate]; _pollTimer = nil;
        [NSNotificationCenter.defaultCenter removeObserver:self];
    }
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
@end
