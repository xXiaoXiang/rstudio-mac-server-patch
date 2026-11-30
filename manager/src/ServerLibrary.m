/* Copyright (C) 2026 by Posit Software, PBC
 * Licensed under the GNU Affero General Public License, version 3. */
#import "ServerLibrary.h"

static NSString *shellQuote(NSString *value)
{
   return [NSString stringWithFormat:@"'%@'", [value stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static BOOL matches(NSString *value, NSString *expression)
{
   NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:expression options:0 error:nil];
   return [pattern numberOfMatchesInString:value options:0 range:NSMakeRange(0, value.length)] == 1;
}

NSString *RStudioSharedLibraryCommands(NSString *source, NSString *operation,
                                      NSString *username, NSString *value,
                                      NSString **error)
{
   NSString *problem = nil;
   NSString *library = nil;
   BOOL needsLibrary = [@[@"grant", @"revoke", @"r-example"] containsObject:operation];
   if (needsLibrary && [source isEqualToString:@"homebrew"])
   {
      if (!matches(value, @"\\A[0-9]+\\.[0-9]+\\z"))
         problem = @"Enter the R major.minor version, for example 4.6.";
      else
         library = [NSString stringWithFormat:@"/opt/homebrew/lib/R/%@/site-library", value];
   }
   else if (needsLibrary && [source isEqualToString:@"conda"])
   {
      if (!value.isAbsolutePath || [value isEqualToString:@"/"] ||
          [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
          [value.pathComponents containsObject:@".."] || [value.pathComponents containsObject:@"."])
         problem = @"Enter an absolute Conda environment path without control characters, . or ...";
      else
         library = [value stringByAppendingPathComponent:@"lib/R/rstudio-library"];
   }
   else if (needsLibrary)
      problem = @"Choose Homebrew or Conda.";

   NSArray *operations = @[@"create-group", @"add-user", @"remove-user", @"grant", @"revoke", @"r-example"];
   if (![operations containsObject:operation])
      problem = @"Choose a supported sharing operation.";
   if (([operation isEqualToString:@"add-user"] || [operation isEqualToString:@"remove-user"]) &&
       (!matches(username, @"^[a-z][a-z0-9_]{0,30}$") ||
        [username rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound))
      problem = @"Enter a lowercase account name beginning with a letter (maximum 31 characters).";
   if (problem)
   {
      if (error) *error = problem;
      return nil;
   }

   if ([operation isEqualToString:@"create-group"])
      return @"# Run in your own Terminal. Creating a supplementary group does not\n"
              "# enroll users, change their primary groups or enable library sharing.\n"
              "if /usr/bin/dscl /Local/Default -read /Groups/rstudio >/dev/null 2>&1; then\n"
              "  /usr/bin/dscl /Local/Default -read /Groups/rstudio\n"
              "else\n"
              "  sudo /usr/sbin/dseditgroup -o create -r 'RStudio shared R library users' rstudio\n"
              "fi\n";
   if ([operation isEqualToString:@"add-user"] || [operation isEqualToString:@"remove-user"])
      return [NSString stringWithFormat:
         @"# The rstudio group must already exist. Primary group and hidden status\n"
          "# are preserved. Quit the user's R session and reconnect afterwards.\n"
          "sudo /usr/sbin/dseditgroup -o edit %@ %@ -t user rstudio\n"
          "/usr/sbin/dseditgroup -o checkmember -m %@ rstudio\n",
          [operation isEqualToString:@"add-user"] ? @"-a" : @"-d",
          shellQuote(username), shellQuote(username)];
   if ([operation isEqualToString:@"r-example"])
   {
      NSString *rPath = [library stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
      rPath = [rPath stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
      return [NSString stringWithFormat:
         @"# R code: run inside the user's R session after granting group access.\n"
          "# .libPaths()[1] is the default installation destination.\n"
          "shared <- \"%@\"\n"
          "if (dir.exists(shared) && file.access(shared, 2L) == 0L) {\n"
          "  .libPaths(c(shared, .libPaths()))\n"
          "}\n"
          ".libPaths()\n\n"
          "# Install to the shared library explicitly:\n"
          "install.packages(\"PACKAGE_NAME\", lib = shared)\n\n"
          "# To choose shared installs by default in future Homebrew R sessions,\n"
          "# put the guarded .libPaths() block above in your own ~/.Rprofile.\n"
          "# User/project profiles and renv can choose other library paths.\n", rPath];
   }

   NSString *directoryACL = @"group:rstudio allow list,search,read,write,append,execute,delete_child,readattr,writeattr,readextattr,writeextattr,readsecurity,file_inherit,directory_inherit";
   NSString *fileACL = @"group:rstudio allow read,write,append,execute,readattr,writeattr,readextattr,writeextattr,readsecurity";
   BOOL grant = [operation isEqualToString:@"grant"];
   return [NSString stringWithFormat:
      @"# Run in your own Terminal after creating the rstudio group.\n"
       "# Review the path. Only this R package library is affected.\n"
       "# Members can change shared packages; use a mutually trusted group.\n"
       "LIB=%@\n"
       "/usr/bin/dscl /Local/Default -read /Groups/rstudio >/dev/null || exit 1\n"
       "[ -d \"$LIB\" ] && [ ! -L \"$LIB\" ] || { echo 'Expected an existing, non-symlink package library'; exit 1; }\n"
       "/bin/ls -lde \"$LIB\"\n"
       "# find -P does not follow symlinks into other directories.\n"
       "sudo /usr/bin/find -P \"$LIB\" -type d -exec /bin/chmod %@ %@ {} +\n"
       "sudo /usr/bin/find -P \"$LIB\" -type f -exec /bin/chmod %@ %@ {} +\n"
       "/bin/ls -lde \"$LIB\"\n\n"
       "%@",
       shellQuote(library), grant ? @"+a" : @"-a", shellQuote(directoryACL),
       grant ? @"+a" : @"-a", shellQuote(fileACL),
       grant
          ? @"# Directory ACLs are inherited by new packages, including when umask is 077.\n# Granting access does not change Homebrew R's default .libPaths() order.\n# Conda sessions use the shared default only for writable rstudio group members.\n"
          : @"# This removes the listed rstudio group grants, including inherited entries.\n# Existing ownership and other ACLs are preserved. Package owners may still\n# modify their own files. Missing entries may produce a 'not found' message.\n"];
}

@interface ServerLibraryController ()
@property(strong) NSPopUpButton *source;
@property(strong) NSPopUpButton *operation;
@property(strong) NSTextField *username;
@property(strong) NSTextField *value;
@property(strong) NSTextField *valueLabel;
@property(strong) NSTextView *commands;
@end

@implementation ServerLibraryController
- (instancetype)initWithUsername:(NSString *)username
{
   NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 780, 690)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
      backing:NSBackingStoreBuffered defer:NO];
   self = [super initWithWindow:window];
   if (!self) return nil;
   window.title = @"Shared R Library Help";
   [window center];
   NSView *view = window.contentView;
   NSTextField *info = [NSTextField wrappingLabelWithString:
      @"Sharing is optional. These commands create an rstudio supplementary group and grant access to a package-library folder. Run only the commands you choose in your own Terminal. R binaries, Conda packages, primary groups and private homes remain administrator-managed."];
   info.frame = NSMakeRect(24, 593, 730, 75);
   [view addSubview:info];
   self.source = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(20, 551, 350, 30) pullsDown:NO];
   [self.source addItemsWithTitles:@[@"Homebrew R site library", @"Conda R shared package library"]];
   self.source.target = self;
   self.source.action = @selector(changeSource:);
   [view addSubview:self.source];
   self.operation = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(390, 551, 365, 30) pullsDown:NO];
   [self.operation addItemsWithTitles:@[@"Create Sharing Group", @"Add User to Group", @"Remove User from Group",
                                      @"Grant Library Access", @"Remove Group ACL", @"R Library Usage"]];
   self.operation.target = self;
   self.operation.action = @selector(updateCommands:);
   [view addSubview:self.operation];
   NSTextField *account = [NSTextField labelWithString:@"Account name"];
   account.frame = NSMakeRect(24, 513, 160, 22);
   [view addSubview:account];
   self.username = [[NSTextField alloc] initWithFrame:NSMakeRect(190, 510, 560, 27)];
   self.username.stringValue = username ?: @"rstudio_alice";
   self.username.delegate = self;
   [view addSubview:self.username];
   self.valueLabel = [NSTextField labelWithString:@"R major.minor"];
   self.valueLabel.frame = NSMakeRect(24, 473, 160, 22);
   [view addSubview:self.valueLabel];
   self.value = [[NSTextField alloc] initWithFrame:NSMakeRect(190, 470, 560, 27)];
   self.value.delegate = self;
   [view addSubview:self.value];
   NSTextField *explanation = [NSTextField wrappingLabelWithString:
      @"Library write permission and the default installation path are separate. Homebrew uses site-library; Conda uses lib/R/rstudio-library. Never grant write access to the whole Homebrew/Conda installation or R's base library. Group changes require a new R session."];
   explanation.frame = NSMakeRect(24, 392, 730, 66);
   [view addSubview:explanation];
   NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(24, 69, 730, 310)];
   scroll.hasVerticalScroller = YES;
   scroll.hasHorizontalScroller = YES;
   scroll.borderType = NSBezelBorder;
   self.commands = [[NSTextView alloc] initWithFrame:scroll.bounds];
   self.commands.editable = NO;
   self.commands.richText = NO;
   self.commands.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
   self.commands.autoresizingMask = NSViewWidthSizable;
   scroll.documentView = self.commands;
   [view addSubview:scroll];
   NSButton *copy = [NSButton buttonWithTitle:@"Copy Commands" target:self action:@selector(copyCommands:)];
   copy.frame = NSMakeRect(530, 21, 225, 32);
   [view addSubview:copy];
   [self changeSource:nil];
   return self;
}
- (void)changeSource:(id)sender
{
   BOOL conda = self.source.indexOfSelectedItem == 1;
   self.valueLabel.stringValue = conda ? @"Environment folder" : @"R major.minor";
   NSString *prefix = [NSString stringWithContentsOfFile:@"/etc/rstudio/shared-conda-prefix"
      encoding:NSUTF8StringEncoding error:nil];
   prefix = [prefix stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   self.value.stringValue = conda ? (prefix.length ? prefix : @"/Library/RStudioServer/conda-envs/shared-r") : @"4.6";
   [self updateCommands:nil];
}
- (void)controlTextDidChange:(NSNotification *)notification { [self updateCommands:nil]; }
- (void)updateCommands:(id)sender
{
   NSArray *operations = @[@"create-group", @"add-user", @"remove-user", @"grant", @"revoke", @"r-example"];
   NSString *error = nil;
   self.commands.string = RStudioSharedLibraryCommands(
      self.source.indexOfSelectedItem == 1 ? @"conda" : @"homebrew",
      operations[self.operation.indexOfSelectedItem], self.username.stringValue,
      self.value.stringValue, &error) ?: error;
   self.username.enabled = self.operation.indexOfSelectedItem == 1 || self.operation.indexOfSelectedItem == 2;
   self.value.enabled = self.operation.indexOfSelectedItem >= 3;
}
- (void)copyCommands:(id)sender
{
   [NSPasteboard.generalPasteboard clearContents];
   [NSPasteboard.generalPasteboard setString:self.commands.string forType:NSPasteboardTypeString];
}
@end
