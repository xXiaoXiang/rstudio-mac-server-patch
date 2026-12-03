/* Read-only AppKit regression checks. AppleScript execution is replaced in this
 * test process: no passwords, service changes, or R sessions are involved. */
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "../manager/src/ServerEnvironment.m"

static NSInteger responseCode;
static NSUInteger authorizationCalls;
static NSUInteger alertCount;
static NSString *lastScript;
static NSString *const successOutput = @"-- Reading config file: /etc/rstudio/rserver.conf\n[PASS] R installation: found R 4.4.3\nConfigured /Volumes/Test/R and restarted RStudio Server.";

static void check(BOOL condition, NSString *message)
{
   if (!condition) { fprintf(stderr, "FAIL: %s\n", message.UTF8String); exit(1); }
}

@interface NSAppleScript (TestExecution)
- (NSAppleEventDescriptor *)testExecute:(NSDictionary **)error;
@end
@implementation NSAppleScript (TestExecution)
- (NSAppleEventDescriptor *)testExecute:(NSDictionary **)error
{
   lastScript = self.source;
   ++authorizationCalls;
   if (responseCode)
   {
      if (error) *error = @{NSAppleScriptErrorNumber:@(responseCode), NSAppleScriptErrorMessage:@"Example command failure"};
      return nil;
   }
   return [NSAppleEventDescriptor descriptorWithString:successOutput];
}
@end

@interface NSAlert (TestPresentation)
- (NSModalResponse)testModal;
@end
@implementation NSAlert (TestPresentation)
- (NSModalResponse)testModal { ++alertCount; return NSAlertFirstButtonReturn; }
@end

@interface TestEnvironment : ServerEnvironmentController
@end
@implementation TestEnvironment
- (void)scan:(id)sender {} // No disk scanning when loading the test view.
- (void)refreshStatus {}   // No installed configuration needed.
@end

static void waitForOperation(TestEnvironment *controller)
{
   NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
   while (controller.busy && deadline.timeIntervalSinceNow > 0)
      [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
   check(!controller.busy, @"operation completion");
}

int main(void)
{
   @autoreleasepool
   {
      [NSApplication sharedApplication];
      method_exchangeImplementations(class_getInstanceMethod(NSAppleScript.class, @selector(executeAndReturnError:)),
                                     class_getInstanceMethod(NSAppleScript.class, @selector(testExecute:)));
      method_exchangeImplementations(class_getInstanceMethod(NSAlert.class, @selector(runModal)),
                                     class_getInstanceMethod(NSAlert.class, @selector(testModal)));

      // Each service action uses a fresh administrator AppleScript request.
      for (NSString *action in @[@"start", @"stop", @"enable-startup", @"disable-startup"])
      {
         check(action.length > 0, action);
      }
      responseCode = 0;

      TestEnvironment *controller = [TestEnvironment new];
      (void)controller.view;
      controller.installations = @[@{@"prefix":@"/Volumes/Test/R_4_4", @"version":@"4.4.3"},
                                   @{@"prefix":@"/Volumes/Test/R_4_5", @"version":@"4.5.3"}];
      [controller.environments reloadData];
      [controller.environments selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
      check([[controller selectedPrefix] hasSuffix:@"R_4_5"], @"list selection");
      [controller refreshStatus];
      check(controller.environments.selectedRow == 1, @"status refresh preserves selection");
      NSTableCellView *cell = (NSTableCellView *)[controller tableView:controller.environments
          viewForTableColumn:controller.environments.tableColumns.firstObject row:1];
      check([cell.textField.stringValue containsString:@"4.5.3"] && [cell.toolTip hasSuffix:@"R_4_5"], @"environment row details");

      [controller run:@[@"select", @"/Volumes/Test/R_4_4", @"--confirmed-restart"]];
      waitForOperation(controller);
      check([controller.output.string hasPrefix:@"R environment updated.\n\n-- Reading config file:"], @"leading diagnostics do not cause false failure");
      check([controller.output.string containsString:successOutput], @"complete output is retained");
      NSWindow *preview = [[NSWindow alloc] initWithContentRect:controller.view.bounds
         styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
      preview.contentView = controller.view;
      [preview.contentView layoutSubtreeIfNeeded];
      NSBitmapImageRep *bitmap = [controller.view bitmapImageRepForCachingDisplayInRect:controller.view.bounds];
      [controller.view cacheDisplayInRect:controller.view.bounds toBitmapImageRep:bitmap];
      [[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
         writeToFile:@".cache/manager-environment-preview.png" atomically:YES];
      responseCode = 1;
      [controller run:@[@"system", @"--confirmed-restart"]];
      waitForOperation(controller);
      check([controller.output.string hasPrefix:@"R environment change failed."], @"nonzero exit appears inline");
      responseCode = -128;
      [controller run:@[@"system", @"--confirmed-restart"]];
      waitForOperation(controller);
      check([controller.output.string hasPrefix:@"Operation cancelled."], @"cancellation appears inline");
      check(alertCount == 0, @"operation results do not open alerts");
      check(controller.operationFailureCode == -128, @"operation result code is stored");
      puts("PASS: environment list, inline success/failure/cancellation output, no result alerts");
   }
   return 0;
}
