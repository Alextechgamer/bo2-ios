#import <UIKit/UIKit.h>
#import "UNCSession.h"

@interface BO2UNCHostCard : UIPresentationController
@end
@implementation BO2UNCHostCard {
    UIView *_shade;
    CGRect _keyboardOnScreen;
}
- (BOOL)shouldRemovePresentersView { return NO; }
- (UIModalPresentationStyle)adaptivePresentationStyle { return UIModalPresentationNone; }
- (UIModalPresentationStyle)adaptivePresentationStyleForTraitCollection:(UITraitCollection *)traits {
    return UIModalPresentationNone;
}
- (CGRect)frameOfPresentedViewInContainerView {
    UIView *container=self.containerView;
    CGRect area=UIEdgeInsetsInsetRect(container.bounds,container.safeAreaInsets);
    if (!CGRectIsEmpty(_keyboardOnScreen) && container.window) {
        CGRect keyboard=[container convertRect:_keyboardOnScreen fromCoordinateSpace:container.window.screen.coordinateSpace];
        if (CGRectIntersectsRect(area,keyboard)) area.size.height=MAX(0,CGRectGetMinY(keyboard)-CGRectGetMinY(area));
    }
    CGFloat margin=area.size.height<180?2:10;
    CGSize preferred=self.presentedViewController.preferredContentSize;
    CGFloat width=MIN(preferred.width,MAX(0,area.size.width-2*margin));
    CGFloat height=MIN(preferred.height,MAX(0,area.size.height-2*margin));
    return CGRectIntegral(CGRectMake(CGRectGetMidX(area)-width/2,CGRectGetMidY(area)-height/2,width,height));
}
- (void)keyboardChanged:(NSNotification *)note {
    _keyboardOnScreen=[note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    [self.containerView setNeedsLayout];
    [UIView animateWithDuration:[note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue] animations:^{
        [self.containerView layoutIfNeeded];
    }];
}
- (void)presentationTransitionWillBegin {
    [super presentationTransitionWillBegin];
    _shade=[[UIView alloc] initWithFrame:self.containerView.bounds];
    _shade.backgroundColor=[UIColor colorWithWhite:0 alpha:0.62];
    _shade.accessibilityElementsHidden=YES;
    [self.containerView insertSubview:_shade atIndex:0];
    self.presentedView.layer.cornerRadius=14;
    self.presentedView.clipsToBounds=YES;
    self.presentedView.accessibilityViewIsModal=YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardChanged:)
        name:UIKeyboardWillChangeFrameNotification object:nil];
}
- (void)containerViewWillLayoutSubviews {
    [super containerViewWillLayoutSubviews];
    _shade.frame=self.containerView.bounds;
    self.presentedView.frame=self.frameOfPresentedViewInContainerView;
}
- (void)dismissalTransitionDidEnd:(BOOL)completed {
    [super dismissalTransitionDidEnd:completed];
    if (completed) {
        [NSNotificationCenter.defaultCenter removeObserver:self];
        [_shade removeFromSuperview];
    }
}
@end

// Presented over the game. The guest menu receives only the decision and its request ID.
@interface BO2UNCHostForm : UIViewController <UITextFieldDelegate,UIViewControllerTransitioningDelegate>
@property(nonatomic,copy) NSString *initialName;
@property(nonatomic,copy) void (^completion)(NSString *name, NSString *pin);
@end

@implementation BO2UNCHostForm {
    UITextField *_nameField, *_pinField;
    UISegmentedControl *_access;
    UIStackView *_pinGroup;
    UILabel *_feedback;
    UIScrollView *_scroll;
}
- (UIPresentationController *)presentationControllerForPresentedViewController:(UIViewController *)presented
    presentingViewController:(UIViewController *)presenting sourceViewController:(UIViewController *)source {
    return [[BO2UNCHostCard alloc] initWithPresentedViewController:presented presentingViewController:presenting];
}
- (UILabel *)label:(NSString *)text {
    UILabel *label=[UILabel new];
    label.text=text;
    label.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.adjustsFontForContentSizeCategory=YES;
    label.numberOfLines=0;
    return label;
}
- (UITextField *)field:(NSString *)label identifier:(NSString *)identifier {
    UITextField *field=[UITextField new];
    field.borderStyle=UITextBorderStyleRoundedRect;
    field.accessibilityLabel=label;
    field.accessibilityIdentifier=identifier;
    field.autocorrectionType=UITextAutocorrectionTypeNo;
    field.smartQuotesType=UITextSmartQuotesTypeNo;
    field.smartDashesType=UITextSmartDashesTypeNo;
    field.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory=YES;
    field.delegate=self;
    field.returnKeyType=UIReturnKeyDone;
    [field addTarget:self action:@selector(validate) forControlEvents:UIControlEventEditingChanged];
    return field;
}
- (UIStackView *)group:(NSString *)label control:(UIView *)control {
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[[self label:label],control]];
    stack.axis=UILayoutConstraintAxisVertical;
    stack.spacing=4;
    return stack;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"Host Match";
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Cancel"
        style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.navigationItem.leftBarButtonItem.accessibilityIdentifier=@"unc.host.cancel";
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Host Lobby"
        style:UIBarButtonItemStyleDone target:self action:@selector(confirm)];
    self.navigationItem.rightBarButtonItem.accessibilityIdentifier=@"unc.host.confirm";

    _nameField=[self field:@"Lobby name" identifier:@"unc.host.name"];
    _nameField.text=self.initialName;
    _access=[[UISegmentedControl alloc] initWithItems:@[@"Public",@"Private"]];
    _access.accessibilityIdentifier=@"unc.host.access";
    _access.selectedSegmentIndex=0;
    _access.selectedSegmentTintColor=[UIColor colorWithRed:0.39 green:0.23 blue:0.12 alpha:1];
    [_access addTarget:self action:@selector(accessChanged) forControlEvents:UIControlEventValueChanged];
    _pinField=[self field:@"4-digit PIN" identifier:@"unc.host.pin"];
    _pinField.keyboardType=UIKeyboardTypeNumberPad;
    _pinField.secureTextEntry=YES;
    _pinGroup=[self group:@"4-digit PIN" control:_pinField];
    _feedback=[self label:nil];
    _feedback.textColor=UIColor.secondaryLabelColor;
    UIStackView *fields=[[UIStackView alloc] initWithArrangedSubviews:@[
        [self group:@"Lobby name" control:_nameField],[self group:@"Access" control:_access],_pinGroup,_feedback]];
    fields.axis=UILayoutConstraintAxisVertical;
    fields.spacing=12;
    _scroll=[UIScrollView new];
    [self.view addSubview:_scroll];
    [_scroll addSubview:fields];
    _scroll.translatesAutoresizingMaskIntoConstraints=NO;
    fields.translatesAutoresizingMaskIntoConstraints=NO;
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide,*content=_scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [_scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [fields.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [fields.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [fields.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [fields.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [fields.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-40]]];
    [self accessChanged];
}
- (BOOL)textFieldShouldReturn:(UITextField *)field {
    [field resignFirstResponder];
    return YES;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UITextField *editing=_pinField.isFirstResponder?_pinField:(_nameField.isFirstResponder?_nameField:nil);
    if (editing) [_scroll scrollRectToVisible:[editing convertRect:editing.bounds toView:_scroll] animated:NO];
}
- (void)accessChanged {
    _pinGroup.hidden=_access.selectedSegmentIndex==0;
    if (_pinGroup.hidden) {
        [_pinField resignFirstResponder];
        _pinField.text=@"";
    }
    [self validate];
}
- (NSString *)validationError {
    BOOL locked=_access.selectedSegmentIndex==1;
    if (locked && !_pinField.text.length) return @"Enter four digits for this private lobby.";
    return BO2UNCHostValidationError(_nameField.text,locked?_pinField.text:nil);
}
- (void)validate {
    NSString *issue=[self validationError];
    _feedback.text=issue;
    _feedback.hidden=!issue.length;
    self.navigationItem.rightBarButtonItem.enabled=!issue.length;
}
- (void)finishWithName:(NSString *)name pin:(NSString *)pin {
    void (^completion)(NSString *,NSString *)=self.completion;
    self.completion=nil;
    _pinField.text=@"";
    [self dismissViewControllerAnimated:YES completion:^{ if (completion) completion(name,pin); }];
}
- (void)confirm {
    if (![self validationError])
        [self finishWithName:BO2UNCValidatedHostName(_nameField.text) pin:_access.selectedSegmentIndex==1?[_pinField.text copy]:nil];
}
- (void)cancel { [self finishWithName:nil pin:nil]; }
@end
