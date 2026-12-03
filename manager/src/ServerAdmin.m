/* Copyright (C) 2026 by Posit Software, PBC
 * Licensed under the GNU Affero General Public License, version 3. */
#import "ServerAdmin.h"
#import "ServerLibrary.h"
#import "ServerPaths.h"
#include <arpa/inet.h>

NSString *RStudioValidateNetwork(NSString *address, NSString *port)
{
   struct in_addr v4;
   struct in6_addr v6;
   if (!address.length || (inet_pton(AF_INET, address.UTF8String, &v4) != 1 &&
       inet_pton(AF_INET6, address.UTF8String, &v6) != 1))
      return @"Enter a numeric IPv4 or IPv6 address, such as 127.0.0.1, 0.0.0.0 or ::1.";
   NSCharacterSet *nonDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
   if (port.length == 0 || port.length > 5 || [port rangeOfCharacterFromSet:nonDigits].location != NSNotFound ||
       port.integerValue < 1 || port.integerValue > 65535)
      return @"Enter a port between 1 and 65535.";
   return nil;
}

static NSString *quote(NSString *value)
{
   return [NSString stringWithFormat:@"'%@'", [value stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static NSString *commandsOnly(NSString *text)
{
   NSMutableArray<NSString *> *lines = [NSMutableArray array];
   for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
   {
      NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
      if (trimmed.length && ![trimmed hasPrefix:@"#"]) [lines addObject:line];
   }
   return [lines componentsJoinedByString:@"\n"];
}

@interface ServerAccountsController ()
@property(strong) NSTextField *username;
@property(strong) NSTextField *home;
@property(strong) NSButton *hidden;
@property(strong) NSTextView *commands;
@end

@implementation ServerAccountsController
- (void)loadView
{
   NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 712, 620)];
   NSTextField *userLabel = [NSTextField labelWithString:@"User name"];
   userLabel.frame = NSMakeRect(8, 584, 115, 24); [view addSubview:userLabel];
   self.username = [[NSTextField alloc] initWithFrame:NSMakeRect(124, 582, 280, 28)];
   self.username.stringValue = @"rstudio_alice"; self.username.delegate = self; [view addSubview:self.username];
   self.hidden = [NSButton checkboxWithTitle:@"Hidden" target:self action:@selector(updateCommands:)];
   self.hidden.frame = NSMakeRect(424, 582, 130, 28); self.hidden.state = NSControlStateValueOn; [view addSubview:self.hidden];
   NSTextField *homeLabel = [NSTextField labelWithString:@"Home dir"];
   homeLabel.frame = NSMakeRect(8, 544, 115, 24); [view addSubview:homeLabel];
   self.home = [[NSTextField alloc] initWithFrame:NSMakeRect(124, 542, 578, 28)];
   self.home.stringValue = @"/Users/RStudioHomes/rstudio_alice"; self.home.delegate = self; [view addSubview:self.home];
   NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(8, 8, 694, 520)];
   scroll.hasVerticalScroller = YES; scroll.hasHorizontalScroller = YES; scroll.borderType = NSBezelBorder;
   self.commands = [[NSTextView alloc] initWithFrame:scroll.bounds];
   self.commands.editable = NO; self.commands.richText = NO;
   self.commands.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
   self.commands.autoresizingMask = NSViewWidthSizable; scroll.documentView = self.commands; [view addSubview:scroll];
   self.view = view; [self updateCommands:nil];
}

- (void)controlTextDidChange:(NSNotification *)notification { [self updateCommands:nil]; }

- (void)updateCommands:(id)sender
{
   if (!self.isViewLoaded) return;
   NSString *name = self.username.stringValue;
   NSString *home = self.home.stringValue;
   NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^[a-z][a-z0-9_]{0,30}$" options:0 error:nil];
   if ([pattern numberOfMatchesInString:name options:0 range:NSMakeRange(0, name.length)] != 1 ||
       [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
       !home.isAbsolutePath || [home rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
       [home hasSuffix:@"/"] || [@[@".", @".."] containsObject:home.lastPathComponent])
   { self.commands.string = @"Enter a valid user name and absolute home path."; return; }

   NSString *admin = quote(RStudioManagerTool(@"rstudio-server-users"));
   NSString *user = quote(name);
   NSString *quotedHome = quote(home);
   NSString *visibility = self.hidden.state == NSControlStateValueOn ? @"--hidden" : @"--visible";
   NSMutableString *text = [NSMutableString string];
   [text appendFormat:@"# User management\nsudo %@ create-user %@ --home %@ %@\nsudo %@ set-user-visibility %@ %@\nsudo %@ delete-user %@\n",
      admin, user, quotedHome, visibility, admin, user, self.hidden.state == NSControlStateValueOn ? @"hidden" : @"visible", admin, user];
   [text appendString:@"\n# Shared library ACL (optional)\n"];
   [text appendString:@"\nsudo /usr/sbin/dseditgroup -o create -r 'RStudio shared R library users' rstudio"];
   [text appendFormat:@"\nsudo /usr/sbin/dseditgroup -o edit -a %@ -t user rstudio", user];
   [text appendFormat:@"\nsudo /usr/sbin/dseditgroup -o edit -d %@ -t user rstudio", user];
   NSString *prefix = [NSString stringWithContentsOfFile:@"/etc/rstudio/shared-conda-prefix" encoding:NSUTF8StringEncoding error:nil];
   prefix = [prefix stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   NSString *brewGrant = RStudioSharedLibraryCommands(@"homebrew", @"grant", name, @"4.6", nil);
   if (brewGrant) [text appendFormat:@"\n%@", commandsOnly(brewGrant)];
   NSString *brewRevoke = RStudioSharedLibraryCommands(@"homebrew", @"revoke", name, @"4.6", nil);
   if (brewRevoke) [text appendFormat:@"\n%@", commandsOnly(brewRevoke)];
   if (prefix.length)
   {
      NSString *error = nil;
      NSString *grant = RStudioSharedLibraryCommands(@"conda", @"grant", name, prefix, &error);
      if (grant) [text appendFormat:@"\n%@", commandsOnly(grant)];
      NSString *revoke = RStudioSharedLibraryCommands(@"conda", @"revoke", name, prefix, &error);
      if (revoke) [text appendFormat:@"\n%@", commandsOnly(revoke)];
   }
   self.commands.string = text;
}
@end
