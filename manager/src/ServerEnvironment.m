/* Copyright (C) 2026 by Posit Software, PBC
 * Licensed under the GNU Affero General Public License, version 3. */
#import "ServerEnvironment.h"
#import "ServerPaths.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

static NSString *validateCondaR(NSString *prefix)
{
   if (!prefix.isAbsolutePath || [prefix containsString:@"\n"] || [prefix containsString:@"\r"])
      return @"Choose an absolute Conda environment path.";
   int directory = open(prefix.fileSystemRepresentation, O_RDONLY | O_DIRECTORY);
   if (directory < 0)
   {
      int code = errno;
      if (code == EPERM || code == EACCES)
         return [NSString stringWithFormat:@"RStudioServerManager cannot access this directory (%s):\n%@\nGrant Full Disk Access to RStudioServerManager, then quit and reopen it.", strerror(code), prefix];
      return [NSString stringWithFormat:@"Cannot open the selected environment (%s):\n%@", strerror(code), prefix];
   }
   close(directory);
   NSFileManager *files = NSFileManager.defaultManager;
   NSString *r = [prefix stringByAppendingPathComponent:@"bin/R"];
   NSString *history = [prefix stringByAppendingPathComponent:@"conda-meta/history"];
   NSString *library = [prefix stringByAppendingPathComponent:@"lib/R/lib/libR.dylib"];
   if (![files isExecutableFileAtPath:r] || ![files fileExistsAtPath:history] ||
       ![files fileExistsAtPath:library] || ![files fileExistsAtPath:[prefix stringByAppendingPathComponent:@"lib/R/library"]])
      return [NSString stringWithFormat:@"No R environment found at:\n%@", prefix];
   NSTask *lipo = [NSTask new];
   lipo.executableURL = [NSURL fileURLWithPath:@"/usr/bin/lipo"];
   lipo.arguments = @[@"-verify_arch", @"arm64", library];
   NSError *error = nil;
   if (![lipo launchAndReturnError:&error]) return error.localizedDescription;
   [lipo waitUntilExit];
   if (lipo.terminationStatus != 0) return @"R must be built for Apple silicon (arm64).";
   return nil;
}

static NSString *quote(NSString *value)
{
   return [NSString stringWithFormat:@"'%@'", [value stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static NSString *canonicalEnvironmentPath(NSString *path)
{
   return [path stringByResolvingSymlinksInPath].stringByStandardizingPath;
}

@interface ServerEnvironmentController () <NSTableViewDataSource, NSTableViewDelegate>
@property(strong) NSTextField *status;
@property(strong) NSTableView *environments;
@property(strong) NSArray<NSDictionary<NSString *, NSString *> *> *installations;
@property(strong) NSTextView *output;
@property(strong) NSButton *scanButton;
@property(strong) NSButton *selectButton;
@property(strong) NSButton *systemButton;
@property(strong) NSProgressIndicator *progress;
@property BOOL busy;
@property BOOL scanning;
@property NSInteger operationFailureCode;
@end

@implementation ServerEnvironmentController
- (void)loadView
{
   NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 712, 620)];
   self.status = [NSTextField wrappingLabelWithString:@""];
   self.status.frame = NSMakeRect(8, 578, 540, 32);
   self.status.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
   [view addSubview:self.status];
   self.scanButton = [NSButton buttonWithTitle:@"Rescan" target:self action:@selector(scan:)];
   self.scanButton.frame = NSMakeRect(570, 578, 132, 32);
   [view addSubview:self.scanButton];

   NSScrollView *list = [[NSScrollView alloc] initWithFrame:NSMakeRect(8, 292, 694, 274)];
   list.hasVerticalScroller = YES;
   list.borderType = NSBezelBorder;
   self.environments = [[NSTableView alloc] initWithFrame:list.bounds];
   NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"environment"];
   column.width = 670;
   [self.environments addTableColumn:column];
   self.environments.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
   self.environments.headerView = nil;
   self.environments.rowHeight = 64;
   self.environments.intercellSpacing = NSMakeSize(0, 4);
   self.environments.allowsMultipleSelection = NO;
   self.environments.allowsEmptySelection = YES;
   self.environments.usesAlternatingRowBackgroundColors = YES;
   self.environments.dataSource = self;
   self.environments.delegate = self;
   list.documentView = self.environments;
   [view addSubview:list];

   self.selectButton = [NSButton buttonWithTitle:@"Use Selected R" target:self action:@selector(selectEnvironment:)];
   self.selectButton.frame = NSMakeRect(8, 246, 220, 34);
   [view addSubview:self.selectButton];
   self.systemButton = [NSButton buttonWithTitle:@"Use System R" target:self action:@selector(useSystemR:)];
   self.systemButton.frame = NSMakeRect(240, 246, 220, 34);
   [view addSubview:self.systemButton];
   self.progress = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(672, 252, 22, 22)];
   self.progress.style = NSProgressIndicatorStyleSpinning;
   self.progress.displayedWhenStopped = NO;
   [view addSubview:self.progress];

   NSTextField *label = [NSTextField labelWithString:@"Result"];
   label.frame = NSMakeRect(8, 218, 690, 20);
   [view addSubview:label];
   NSScrollView *log = [[NSScrollView alloc] initWithFrame:NSMakeRect(8, 8, 694, 204)];
   log.hasVerticalScroller = YES;
   log.borderType = NSBezelBorder;
   self.output = [[NSTextView alloc] initWithFrame:log.bounds];
   self.output.editable = NO;
   self.output.selectable = YES;
   self.output.richText = NO;
   self.output.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
   self.output.autoresizingMask = NSViewWidthSizable;
   log.documentView = self.output;
   [view addSubview:log];

   self.view = view;
   [self refreshStatus];
   [self scan:nil];
}

- (NSString *)selectedPrefix
{
   NSInteger row = self.environments.selectedRow;
   if (row < 0 || row >= (NSInteger)self.installations.count) return nil;
   return self.installations[row][@"prefix"];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
   return self.installations.count;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
   NSTableCellView *cell = [tableView makeViewWithIdentifier:@"environment" owner:self];
   if (!cell)
   {
      cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, column.width, 64)];
      cell.identifier = @"environment";
      NSTextField *title = [NSTextField labelWithString:@""];
      title.frame = NSMakeRect(12, 34, column.width - 24, 22);
      title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
      title.autoresizingMask = NSViewWidthSizable;
      title.tag = 1;
      cell.textField = title;
      [cell addSubview:title];
      NSTextField *path = [NSTextField labelWithString:@""];
      path.frame = NSMakeRect(12, 10, column.width - 24, 20);
      path.font = [NSFont systemFontOfSize:11];
      path.textColor = NSColor.secondaryLabelColor;
      path.lineBreakMode = NSLineBreakByTruncatingMiddle;
      path.autoresizingMask = NSViewWidthSizable;
      path.tag = 2;
      [cell addSubview:path];
   }
   NSDictionary *record = self.installations[row];
   cell.textField.stringValue = [NSString stringWithFormat:@"%@   ·   R %@", [record[@"prefix"] lastPathComponent], record[@"version"]];
   ((NSTextField *)[cell viewWithTag:2]).stringValue = record[@"prefix"];
   cell.toolTip = record[@"prefix"];
   return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
   [self updateActions];
}

- (void)updateActions
{
   BOOL available = !self.busy && !self.scanning;
   self.scanButton.enabled = available;
   self.selectButton.enabled = available && [self selectedPrefix] != nil;
   self.systemButton.enabled = available;
   if (available) [self.progress stopAnimation:nil];
   else [self.progress startAnimation:nil];
}

- (NSArray<NSString *> *)candidatePrefixes
{
   NSFileManager *fm = NSFileManager.defaultManager;
   NSMutableSet<NSString *> *roots = [NSMutableSet setWithArray:@[@"/opt/conda/envs", @"/opt/miniforge3/envs", @"/opt/miniconda3/envs", @"/opt/anaconda3/envs", @"/opt/homebrew/Caskroom/miniforge/base/envs", @"/usr/local/Caskroom/miniforge/base/envs"]];
   NSString *home = NSHomeDirectory();
   for (NSString *base in @[@"miniforge3", @"miniconda3", @"anaconda3", @"mambaforge", @"micromamba"])
   {
      [roots addObject:[home stringByAppendingPathComponent:[base stringByAppendingPathComponent:@"envs"]]];
      [roots addObject:[home stringByAppendingPathComponent:[base stringByAppendingPathComponent:@"base/envs"]]];
   }
   NSString *registry = [home stringByAppendingPathComponent:@".conda/environments.txt"];
   NSString *registered = [NSString stringWithContentsOfFile:registry encoding:NSUTF8StringEncoding error:nil];
   for (NSString *path in [registered componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
      if (path.length) [roots addObject:[path stringByDeletingLastPathComponent]];
   NSArray *volumes = [fm contentsOfDirectoryAtPath:@"/Volumes" error:nil] ?: @[];
   for (NSString *volume in volumes)
   {
      NSString *root = [@"/Volumes" stringByAppendingPathComponent:volume];
      [roots addObject:[root stringByAppendingPathComponent:@"conda/envs"]];
      [roots addObject:[root stringByAppendingPathComponent:@"envs"]];
      for (NSString *installer in @[@"miniforge3", @"miniconda3", @"anaconda3", @"mambaforge"])
      {
         [roots addObject:[root stringByAppendingPathComponent:[installer stringByAppendingPathComponent:@"envs"]]];
         [roots addObject:[root stringByAppendingPathComponent:[installer stringByAppendingPathComponent:@"base/envs"]]];
      }
   }
   NSMutableSet<NSString *> *prefixes = [NSMutableSet set];
   NSString *current = [NSString stringWithContentsOfFile:@"/etc/rstudio/shared-conda-prefix" encoding:NSUTF8StringEncoding error:nil];
   current = [current stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   if (current.length) [prefixes addObject:current];
   for (NSString *root in roots)
   {
      NSArray *children = [fm contentsOfDirectoryAtPath:root error:nil];
      for (NSString *child in children ?: @[]) [prefixes addObject:[root stringByAppendingPathComponent:child]];
      NSString *base = [root stringByDeletingLastPathComponent];
      if ([fm fileExistsAtPath:[base stringByAppendingPathComponent:@"conda-meta/history"]]) [prefixes addObject:base];
   }
   return [[prefixes allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

- (void)scan:(id)sender
{
   if (self.busy || self.scanning) return;
   NSString *selection = [self selectedPrefix];
   if (!selection.length)
      selection = [[NSString stringWithContentsOfFile:@"/etc/rstudio/shared-conda-prefix" encoding:NSUTF8StringEncoding error:nil]
         stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   if (selection.length) selection = canonicalEnvironmentPath(selection);
   self.scanning = YES;
   [self updateActions];
   dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSFileManager *files = NSFileManager.defaultManager;
      NSMutableArray *records = [NSMutableArray array];
      NSMutableSet<NSString *> *seenPrefixes = [NSMutableSet set];
      for (NSString *prefix in [self candidatePrefixes])
      {
         NSString *actualPrefix = canonicalEnvironmentPath(prefix);
         if ([seenPrefixes containsObject:actualPrefix] ||
             ![files isExecutableFileAtPath:[actualPrefix stringByAppendingPathComponent:@"bin/R"]] ||
             ![files fileExistsAtPath:[actualPrefix stringByAppendingPathComponent:@"conda-meta/history"]] ||
             ![files fileExistsAtPath:[actualPrefix stringByAppendingPathComponent:@"lib/R/library"]])
            continue;
         [seenPrefixes addObject:actualPrefix];
         // Read R's package metadata rather than executing every candidate.
         NSString *description = [NSString stringWithContentsOfFile:
            [actualPrefix stringByAppendingPathComponent:@"lib/R/library/base/DESCRIPTION"] encoding:NSUTF8StringEncoding error:nil];
         NSString *version = @"unknown";
         for (NSString *line in [description componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
            if ([line hasPrefix:@"Version:"])
               version = [[line substringFromIndex:8] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
         [records addObject:@{@"prefix":actualPrefix, @"version":version}];
      }
      dispatch_async(dispatch_get_main_queue(), ^{
         self.installations = records;
         [self.environments reloadData];
         for (NSUInteger i = 0; i < records.count; ++i)
            if ([records[i][@"prefix"] isEqualToString:selection])
               [self.environments selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
         self.scanning = NO;
         if (!records.count)
            self.output.string = @"No Conda R environments found. Check that the volume is mounted and Manager can access it, then Rescan.";
         [self refreshStatus];
         [self updateActions];
      });
   });
}

- (void)refreshStatus
{
   NSString *prefix = [[NSString stringWithContentsOfFile:@"/etc/rstudio/shared-conda-prefix" encoding:NSUTF8StringEncoding error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   if (prefix.length) prefix = canonicalEnvironmentPath(prefix);
   self.status.stringValue = prefix.length ? [@"Selected R: " stringByAppendingString:prefix] : @"System R selected";
}

- (void)run:(NSArray<NSString *> *)arguments
{
   if (self.busy || self.scanning) return;
   NSString *tool = RStudioManagerTool(@"rstudio-server-conda");
   NSMutableArray *parts = [NSMutableArray arrayWithObject:quote(tool)];
   for (NSString *arg in arguments) [parts addObject:quote(arg)];
   NSString *command = [@"cd / && " stringByAppendingString:[[parts componentsJoinedByString:@" "] stringByAppendingString:@" 2>&1"]];
   command = [command stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
   command = [command stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
   NSString *source = [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", command];
   self.busy = YES;
   self.output.string = @"Waiting for administrator authorization…";
   [self updateActions];
   dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSDictionary *error = nil;
      NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
      NSAppleEventDescriptor *result = [script executeAndReturnError:&error];
      // A successful do-shell-script result means exit status 0, regardless
      // of leading config checks or other diagnostic output.
      NSString *message = result.stringValue ?: error[NSAppleScriptErrorMessage] ?: @"The operation did not complete.";
      NSString *heading = result ? @"R environment updated." :
         ([error[NSAppleScriptErrorNumber] integerValue] == -128 ? @"Operation cancelled." : @"R environment change failed.");
      NSInteger failureCode = result ? 0 : [error[NSAppleScriptErrorNumber] integerValue];
      dispatch_async(dispatch_get_main_queue(), ^{
         self.operationFailureCode = failureCode;
         self.output.string = [NSString stringWithFormat:@"%@\n\n%@", heading, message];
         [self.output scrollRangeToVisible:NSMakeRange(0, 0)];
         self.busy = NO;
         [self refreshStatus];
         [self updateActions];
         if (self.view.window)
         {
            [self.view.window makeKeyAndOrderFront:nil];
            [NSApp activateIgnoringOtherApps:YES];
         }
      });
   });
}

- (BOOL)confirmRestart
{
   NSAlert *alert = [NSAlert new]; alert.messageText = @"Switch R environment?";
   alert.informativeText = @"Running R sessions will be forcibly stopped. Save your work first.";
   [alert addButtonWithTitle:@"Cancel"]; [alert addButtonWithTitle:@"Restart and Switch R"];
   return [alert runModal] == NSAlertSecondButtonReturn;
}
- (void)selectEnvironment:(id)sender
{
   if (self.busy || self.scanning) return;
   NSString *prefix = [self selectedPrefix];
   if (!prefix.length) return;
   prefix = canonicalEnvironmentPath(prefix);
   NSString *current = [[NSString stringWithContentsOfFile:@"/etc/rstudio/shared-conda-prefix" encoding:NSUTF8StringEncoding error:nil]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   if (current.length) current = canonicalEnvironmentPath(current);
   if ([current isEqualToString:prefix])
   {
      self.output.string = @"This R environment is already selected.";
      return;
   }
   NSString *validation = validateCondaR(prefix);
   if (validation) { self.output.string = validation; return; }
   self.operationFailureCode = 0;
   if ([self confirmRestart]) [self run:@[@"select", prefix, @"--confirmed-restart"]];
   else self.operationFailureCode = -128;
}
- (void)useSystemR:(id)sender
{
   if (self.busy || self.scanning) return;
   if (![NSFileManager.defaultManager fileExistsAtPath:@"/etc/rstudio/shared-conda-prefix"])
   {
      self.output.string = @"System R is already selected.";
      return;
   }
   self.operationFailureCode = 0;
   if ([self confirmRestart]) [self run:@[@"system", @"--confirmed-restart"]];
   else self.operationFailureCode = -128;
}
@end
