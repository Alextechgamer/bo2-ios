#import "UNCServerBrowser.h"
#import "UNCDirectory.h"

@implementation BO2UNCServerBrowser {
    NSArray<NSDictionary *> *_servers;
    NSArray<NSDictionary *> *_rows;
    BO2UNCDirectoryRequest *_request;
    UISegmentedControl *_filter;
    UILabel *_status;
    NSTimer *_timer;
    BOOL _visible;
    NSUInteger _generation;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"UNC Servers";
    self.view.accessibilityIdentifier=@"unc-browser";
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(refreshServers)];
    _filter=[[UISegmentedControl alloc] initWithItems:@[@"All",@"Multiplayer",@"Zombies"]];
    _filter.selectedSegmentIndex=0;[_filter addTarget:self action:@selector(filterChanged) forControlEvents:UIControlEventValueChanged];
    _filter.accessibilityIdentifier=@"unc-filter";
    _status=[UILabel new];_status.numberOfLines=0;_status.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _status.text=@"Loading server list…";_status.accessibilityIdentifier=@"unc-status";
    UILabel *notice=[UILabel new];notice.numberOfLines=0;notice.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    notice.text=self.joinServer?@"Experimental Multiplayer joining. Select a server to try connecting; a private server (lock) asks for its PIN. Crossplay is still being tested. Steam play remains available from the launcher.":@"Browse only. Joining UNC matches is not available in this build. Steam play remains available from the launcher.";
    UIStackView *header=[[UIStackView alloc] initWithArrangedSubviews:@[_filter,notice,_status]];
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
    [self.refreshControl endRefreshing];self.navigationItem.rightBarButtonItem.enabled=YES;
    if(_servers)_status.text=@"Refresh to update the server list.";
}
- (void)resume {
    if(!_visible || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    [_timer invalidate];__weak typeof(self) weakSelf=self;
    _timer=[NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer){[weakSelf refreshServers];}];
    [self refreshServers];
}
- (void)rebuildRows {
    NSString *mode=_filter.selectedSegmentIndex==1?@"mp":_filter.selectedSegmentIndex==2?@"zm":nil;
    NSMutableArray *result=[NSMutableArray new];
    for(NSDictionary *row in _servers)if(!mode || [row[@"mode"] isEqual:mode])[result addObject:row];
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
    label.text=_servers?@"No servers match this filter.":@"No server list loaded.";self.tableView.backgroundView=label;
}
- (void)refreshServers {
    if(!_visible || _request || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) { [self.refreshControl endRefreshing];return; }
    _status.text=@"Refreshing server list…";self.navigationItem.rightBarButtonItem.enabled=NO;
    NSUInteger generation=++_generation;__weak typeof(self) weakSelf=self;
    _request=[BO2UNCDirectoryRequest new];
    [_request start:^(NSArray<NSDictionary *> *rows,NSError *error){
        typeof(self) self=weakSelf;if(!self || !self->_visible || generation!=self->_generation)return;
        self->_request=nil;[self.refreshControl endRefreshing];self.navigationItem.rightBarButtonItem.enabled=YES;
        if(error)self->_status.text=self->_servers?@"Could not refresh. Showing the previous list; it may be out of date.":@"Could not load UNC servers. Try Refresh.";
        else {self->_servers=rows;self->_status.text=[NSString stringWithFormat:@"%lu servers · Updated %@",(unsigned long)rows.count,
            [NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle]];}
        [self rebuildRows];[self.tableView reloadData];[self updateEmpty];[self.view setNeedsLayout];
    }];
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
            :@"Choose a player name. This experimental connection may fail; reopen the app to retry.")
        preferredStyle:UIAlertControllerStyleAlert];
    if(reason){[prompt addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];}
    else {
        [prompt addTextFieldWithConfigurationHandler:^(UITextField *field){
            field.placeholder=@"Player name";field.text=[NSUserDefaults.standardUserDefaults stringForKey:@"BO2UNCPlayerName"];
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
