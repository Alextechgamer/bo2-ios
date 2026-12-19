#import "UNCServerBrowser.h"
#import "UNCDirectory.h"
#import "UNCSession.h"

@implementation BO2UNCServerBrowser {
    NSArray<NSDictionary *> *_servers;
    NSArray<NSDictionary *> *_rows;
    BO2UNCDirectoryRequest *_request;
    UISegmentedControl *_filter;
    UISegmentedControl *_serverOrder;
    UIBarButtonItem *_filterButton;
    NSMutableDictionary<NSString *,NSString *> *_criteria;
    UILabel *_status;
    UILabel *_reason;
    NSTimer *_timer;
    BOOL _visible;
    NSUInteger _generation;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"UNC Servers";
    self.view.accessibilityIdentifier=@"unc-browser";
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    UIBarButtonItem *refresh=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshServers)];
    refresh.accessibilityIdentifier=@"unc-refresh";
    UIBarButtonItem *find=self.findMatch?[[UIBarButtonItem alloc] initWithTitle:@"Find Match" style:UIBarButtonItemStylePlain target:self action:@selector(chooseMode:)]:nil;
    find.accessibilityIdentifier=@"unc-find-match";
    _criteria=[NSMutableDictionary new];
    _filterButton=[[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal.decrease.circle"] menu:nil];
    _filterButton.accessibilityLabel=@"Server Filters";
    _filterButton.accessibilityIdentifier=@"unc-server-filters";
    [self updateFilterMenu];
    self.navigationItem.rightBarButtonItems=find?@[refresh,find,_filterButton]:@[refresh,_filterButton];
    _filter=[[UISegmentedControl alloc] initWithItems:@[@"All",@"Multiplayer",@"Zombies"]];
    _filter.selectedSegmentIndex=0;[_filter addTarget:self action:@selector(filterChanged) forControlEvents:UIControlEventValueChanged];
    _filter.accessibilityIdentifier=@"unc-filter";
    if (self.runningMode) {
        _filter.selectedSegmentIndex=[self.runningMode isEqual:@"zm"] ? 2 : 1;
        _filter.enabled=NO;
    }
    _status=[UILabel new];_status.numberOfLines=0;_status.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _status.text=@"Loading server list…";_status.accessibilityIdentifier=@"unc-status";
    // The reason the player is back here (a failed or cancelled join), above everything else.
    _reason=[UILabel new];_reason.numberOfLines=0;_reason.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _reason.textColor=UIColor.systemRedColor;_reason.text=self.message;_reason.hidden=!self.message.length;_reason.accessibilityIdentifier=@"unc-reason";
    UILabel *notice=[UILabel new];notice.numberOfLines=0;notice.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    notice.text=self.joinServer?@"Select a server or use Find Match. Private servers require a PIN. For Zombies, choose a match in progress.":@"Browse only. Joining UNC matches is not available in this build. Steam play remains available from the launcher.";
    _serverOrder=[[UISegmentedControl alloc] initWithItems:@[@"Popular",@"Recent"]];
    _serverOrder.selectedSegmentIndex=0;
    _serverOrder.accessibilityIdentifier=@"unc-server-order";
    [_serverOrder addTarget:self action:@selector(filterChanged) forControlEvents:UIControlEventValueChanged];
    UIStackView *header=[[UIStackView alloc] initWithArrangedSubviews:@[_reason,_filter,_serverOrder,notice,_status]];
    header.axis=UILayoutConstraintAxisVertical;header.spacing=8;header.layoutMargins=UIEdgeInsetsMake(12,16,12,16);header.layoutMarginsRelativeArrangement=YES;
    self.tableView.tableHeaderView=header;
    self.tableView.rowHeight=UITableViewAutomaticDimension;self.tableView.estimatedRowHeight=80;
    self.refreshControl=[UIRefreshControl new];[self.refreshControl addTarget:self action:@selector(refreshServers) forControlEvents:UIControlEventValueChanged];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(suspend) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resume) name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];UIView *header=self.tableView.tableHeaderView;
    CGFloat width=self.tableView.bounds.size.width;
    CGSize size=[header systemLayoutSizeFittingSize:CGSizeMake(width,UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    if(fabs(header.frame.size.height-size.height)>0.5 || header.frame.size.width!=width) {
        header.frame=CGRectMake(0,0,width,size.height);self.tableView.tableHeaderView=header;
    }
}
- (void)viewDidAppear:(BOOL)animated {[super viewDidAppear:animated];_visible=YES;[self resume];}
- (void)viewWillDisappear:(BOOL)animated {_visible=NO;[self suspend];[super viewWillDisappear:animated];}
- (void)dealloc {[NSNotificationCenter.defaultCenter removeObserver:self];[_timer invalidate];[_request cancel];}
- (void)close {[self dismissViewControllerAnimated:YES completion:nil];}
- (void)suspend {
    ++_generation;[_timer invalidate];_timer=nil;[_request cancel];_request=nil;
    [self.refreshControl endRefreshing];for(UIBarButtonItem *item in self.navigationItem.rightBarButtonItems)item.enabled=YES;
    if(_servers)_status.text=@"Refresh to update the server list.";
}
- (void)resume {
    if(!_visible || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    [_timer invalidate];__weak typeof(self) weakSelf=self;
    _timer=[NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer){[weakSelf refreshServers];}];
    [self refreshServers];
}
- (void)updateFilterMenu {
    NSMutableArray *groups=[NSMutableArray new];
    __weak typeof(self) weakSelf=self;
    for (NSArray *group in @[@[@"Status",@"All",@"In Lobby",@"In Match"],
                             @[@"Access",@"All",@"Public",@"PIN Required"],
                             @[@"Capacity",@"All",@"Has Space",@"Full"]]) {
        NSString *key=group.firstObject;
        NSMutableArray *choices=[NSMutableArray new];
        for (NSUInteger i=1;i<group.count;i++) {
            NSString *choice=group[i];
            UIAction *action=[UIAction actionWithTitle:choice image:nil identifier:nil handler:^(UIAction *sender){
                typeof(self) self=weakSelf;
                if (!self) return;
                self->_criteria[key]=[choice isEqual:@"All"]?nil:choice;
                [self updateFilterMenu];
                [self filterChanged];
            }];
            action.state=[choice isEqual:(_criteria[key]?:@"All")]?UIMenuElementStateOn:UIMenuElementStateOff;
            [choices addObject:action];
        }
        [groups addObject:[UIMenu menuWithTitle:key children:choices]];
    }
    _filterButton.menu=[UIMenu menuWithTitle:@"Server Filters" children:groups];
    _filterButton.image=[UIImage systemImageNamed:_criteria.count?@"line.3.horizontal.decrease.circle.fill":@"line.3.horizontal.decrease.circle"];
}
- (void)rebuildRows {
    NSString *mode=_filter.selectedSegmentIndex==1?@"mp":_filter.selectedSegmentIndex==2?@"zm":nil;
    NSMutableArray *result=[NSMutableArray new];
    for (NSDictionary *row in _servers) {
        if (mode && ![row[@"mode"] isEqual:mode]) continue;
        NSString *state=_criteria[@"Status"];
        if (state && ![row[@"state"] isEqual:([state isEqual:@"In Lobby"]?@"lobby":@"match")]) continue;
        NSString *access=_criteria[@"Access"];
        if (access && [access isEqual:@"PIN Required"]!=[row[@"locked"] boolValue]) continue;
        NSString *capacity=_criteria[@"Capacity"];
        BOOL full=[row[@"players"] integerValue]>=[row[@"max"] integerValue];
        if (capacity && [capacity isEqual:@"Full"]!=full) continue;
        [result addObject:row];
    }
    if (_serverOrder.selectedSegmentIndex==1) {
        NSArray *history=[NSUserDefaults.standardUserDefaults stringArrayForKey:@"BO2UNCRecentServerIDs"];
        NSMutableDictionary *available=[NSMutableDictionary new];
        for (NSDictionary *row in result) available[row[@"id"]]=row;
        [result removeAllObjects];
        for (NSString *serverID in history) {
            NSDictionary *row=available[serverID];
            if (row) [result addObject:row];
        }
        _rows=[result copy];
        return;
    }
    _rows=[result sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        NSComparisonResult c=[b[@"players"] compare:a[@"players"]];
        if(c==NSOrderedSame)c=[a[@"hostname"] compare:b[@"hostname"]];
        return c==NSOrderedSame?[a[@"id"] compare:b[@"id"]]:c;
    }];
}
- (void)filterChanged {[self rebuildRows];[self.tableView reloadData];[self updateEmpty];}
- (void)updateEmpty {
    if(_rows.count) {self.tableView.backgroundView=nil;return;}
    UILabel *label=[UILabel new];label.textAlignment=NSTextAlignmentCenter;label.numberOfLines=0;
    label.text=!_servers?@"No server list loaded.":_serverOrder.selectedSegmentIndex==1?
        @"No recently joined servers are listed for this filter.":@"No servers match this filter.";
    self.tableView.backgroundView=label;
}
- (void)refreshServers {
    if(!_visible || _request || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) { [self.refreshControl endRefreshing];return; }
    _status.text=@"Refreshing server list…";self.navigationItem.rightBarButtonItems.firstObject.enabled=NO;
    NSUInteger generation=++_generation;__weak typeof(self) weakSelf=self;
    _request=[BO2UNCDirectoryRequest new];
    [_request start:^(NSArray<NSDictionary *> *rows,NSError *error){
        typeof(self) self=weakSelf;if(!self || !self->_visible || generation!=self->_generation)return;
        self->_request=nil;[self.refreshControl endRefreshing];self.navigationItem.rightBarButtonItems.firstObject.enabled=YES;
        if(error)self->_status.text=self->_servers?@"Could not refresh. Showing the previous list; it may be out of date.":@"Could not load UNC servers. Try Refresh.";
        else {self->_servers=rows;self->_status.text=[NSString stringWithFormat:@"%lu servers · Updated %@",(unsigned long)rows.count,
            [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle]];}
        [self rebuildRows];[self.tableView reloadData];[self updateEmpty];[self.view setNeedsLayout];
    }];
}
// Find Match: pick a mode, then (when the game is not running yet) a player name; the launcher chooses the server.
- (void)chooseMode:(UIBarButtonItem *)sender {
    if(!_servers){_status.text=@"Wait for the server list to load, then choose Find Match.";return;}
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:@"Find Match" message:@"Choose a mode. You are put into the best open server for it; Party Modes are not included." preferredStyle:UIAlertControllerStyleActionSheet];
    menu.popoverPresentationController.barButtonItem=sender;
    for(NSDictionary *mode in BO2UNCFindModes(_servers)) {
        BOOL zombies=[mode[@"key"] isEqual:@"zombies"];
        if ((_filter.selectedSegmentIndex==1 && zombies) || (_filter.selectedSegmentIndex==2 && !zombies)) continue;
        [menu addAction:[UIAlertAction actionWithTitle:mode[@"name"] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){[self nameThenFind:mode];}]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:menu animated:YES completion:nil];
}
- (void)nameThenFind:(NSDictionary *)mode {
    void (^start)(NSString *)=^(NSString *name){
        NSArray *rows=[self->_servers copy];
        void (^find)(NSDictionary *,NSArray *,NSString *)=self.findMatch;
        [self dismissViewControllerAnimated:YES completion:^{if(find)find(mode,rows,name);}];
    };
    if(self.lockedName.length){start(self.lockedName);return;}
    UIAlertController *prompt=[UIAlertController alertControllerWithTitle:@"Find Match" message:[NSString stringWithFormat:@"Choose a player name for %@.",mode[@"name"]] preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field){
        field.placeholder=@"Player name";field.text=[NSUserDefaults.standardUserDefaults stringForKey:@"BO2UNCPlayerName"];
        field.autocorrectionType=UITextAutocorrectionTypeNo;field.autocapitalizationType=UITextAutocapitalizationTypeNone;
    }];
    [prompt addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [prompt addAction:[UIAlertAction actionWithTitle:@"Search" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        NSString *name=[prompt.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(!BO2UNCPlayerNameValid(name)) {
            self->_status.text=@"Use 3–16 letters, numbers, spaces, underscores, periods or hyphens. Choose a name other than Player.";return;
        }
        [NSUserDefaults.standardUserDefaults setObject:name forKey:@"BO2UNCPlayerName"];
        start(name);
    }]];
    [self presentViewController:prompt animated:YES completion:nil];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {return _rows.count;}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell=[tableView dequeueReusableCellWithIdentifier:@"server"];
    if(!cell)cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"server"];
    NSDictionary *r=_rows[indexPath.row];
    cell.textLabel.text=[NSString stringWithFormat:@"%@%@   %@/%@",[r[@"locked"] boolValue]?@"🔒 ":@"",r[@"hostname"],r[@"players"],r[@"max"]];
    cell.textLabel.numberOfLines=2;cell.detailTextLabel.numberOfLines=2;
    NSDictionary *platforms=@{@"pc":@"PC",@"android":@"Android",@"ios":@"iPhone",@"switch":@"Switch",@"nx":@"Switch / Android",@"wiiu":@"Wii U"};
    cell.detailTextLabel.text=[NSString stringWithFormat:@"%@ · %@ · %@ · %@\n%@",[r[@"mode"] isEqual:@"mp"]?@"Multiplayer":@"Zombies",
        r[@"mapname"],r[@"gametype"],platforms[r[@"plat"]]?:@"Unknown platform",[r[@"state"] isEqual:@"match"]?@"In match":[r[@"state"] isEqual:@"lobby"]?@"In lobby":@"Unknown state"];
    cell.selectionStyle=self.joinServer?UITableViewCellSelectionStyleDefault:UITableViewCellSelectionStyleNone;return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if(!self.joinServer || indexPath.row>=_rows.count)return;
    NSDictionary *server=[_rows[indexPath.row] copy];
    NSString *reason=BO2UNCJoinUnavailableReason(server);
    // Refusals come first: a private server that could not be joined anyway never asks for its PIN.
    BOOL needsPIN=!reason && BO2UNCServerNeedsPIN(server);
    UIAlertController *prompt=[UIAlertController alertControllerWithTitle:reason?@"Cannot Join":needsPIN?@"Join Private UNC Server":@"Join UNC Match"
        message:reason?:(needsPIN?@"This server is private. Choose a player name and enter its 4-digit PIN. The PIN is only used for this join and is not saved."
            :@"Choose a player name. This experimental connection may fail; if it does, you come back to this list.")
        preferredStyle:UIAlertControllerStyleAlert];
    if(reason){[prompt addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];}
    else {
        [prompt addTextFieldWithConfigurationHandler:^(UITextField *field){
            field.placeholder=@"Player name";field.text=self.lockedName.length?self.lockedName:[NSUserDefaults.standardUserDefaults stringForKey:@"BO2UNCPlayerName"];
            field.enabled=!self.lockedName.length;
            field.autocorrectionType=UITextAutocorrectionTypeNo;field.autocapitalizationType=UITextAutocapitalizationTypeNone;
        }];
        if(needsPIN) {
            [prompt addTextFieldWithConfigurationHandler:^(UITextField *field){
                // Native secure entry, digits only: nothing here is stored, suggested or autofilled.
                field.placeholder=@"4-digit PIN";field.secureTextEntry=YES;field.keyboardType=UIKeyboardTypeNumberPad;
                field.autocorrectionType=UITextAutocorrectionTypeNo;field.autocapitalizationType=UITextAutocapitalizationTypeNone;
                field.spellCheckingType=UITextSpellCheckingTypeNo;field.accessibilityIdentifier=@"unc-pin";
            }];
        }
        [prompt addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [prompt addAction:[UIAlertAction actionWithTitle:@"Join" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
            NSString *name=[prompt.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if(!BO2UNCPlayerNameValid(name)) {
                self->_status.text=@"Use 3–16 letters, numbers, spaces, underscores, periods or hyphens. Choose a name other than Player.";return;
            }
            NSString *pin=nil;
            if(needsPIN) {
                UITextField *pinField=prompt.textFields.lastObject;
                pin=[pinField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];pinField.text=nil;
                if(!BO2UNCPinValid(pin)) {self->_status.text=@"A private server's PIN is exactly 4 digits. Select the server again to retry.";return;}
            }
            [NSUserDefaults.standardUserDefaults setObject:name forKey:@"BO2UNCPlayerName"];
            void (^join)(NSDictionary *,NSString *,NSString *)=self.joinServer;
            [self dismissViewControllerAnimated:YES completion:^{if(join)join(server,name,pin);}];
        }]];
    }
    [self presentViewController:prompt animated:YES completion:nil];
}
@end
