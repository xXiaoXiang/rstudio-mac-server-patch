/*
 * Copyright (C) 2026 by Posit Software, PBC
 * Licensed under the GNU Affero General Public License, version 3.
 */

#import <Cocoa/Cocoa.h>
#import <ServiceManagement/ServiceManagement.h>
#import "ServerAdmin.h"
#import "ServerEnvironment.h"
#import "ServerLibrary.h"
#import "ServerPaths.h"
#include <libproc.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

static void setStatus(NSTextField *label, NSString *prefix, NSString *state, BOOL positive)
{
   NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
      initWithString:[prefix stringByAppendingString:state]
      attributes:@{NSForegroundColorAttributeName:NSColor.labelColor,
                   NSFontAttributeName:label.font}];
   [text addAttribute:NSForegroundColorAttributeName
      value:positive ? NSColor.systemGreenColor : NSColor.systemRedColor
      range:NSMakeRange(prefix.length, state.length)];
   label.attributedStringValue = text;
}

@interface ServerAppDelegate : NSObject <NSApplicationDelegate>
@property(strong) NSWindow *window;
@property(strong) NSTextField *serverStatusLabel;
@property(strong) NSTextField *startupStatusLabel;
@property(strong) NSButton *serverButton;
@property(strong) NSButton *startupButton;
@property(strong) ServerAccountsController *accountsController;
@property(strong) ServerEnvironmentController *environmentController;
@end

@implementation ServerAppDelegate

- (void)refreshStatus
{
   NSString *server = [RStudioServerBinPath() stringByAppendingPathComponent:@"rserver"];
   int size = proc_listallpids(NULL, 0);
   BOOL running = NO;
   if (size > 0)
   {
      size_t capacity = (size_t)size + 64;
      pid_t *pids = calloc(capacity, sizeof(pid_t));
      if (pids)
      {
         int count = proc_listallpids(pids, (int)(capacity * sizeof(pid_t)));
         for (int i = 0; i < count && (size_t)i < capacity; ++i)
         {
            char path[PROC_PIDPATHINFO_MAXSIZE];
            if (proc_pidpath(pids[i], path, sizeof(path)) > 0 &&
                [server isEqualToString:[NSString stringWithUTF8String:path]])
            { running = YES; break; }
         }
         free(pids);
      }
   }
   setStatus(self.serverStatusLabel, @"RStudio Server Status: ", running ? @"Running" : @"Dead", running);
   self.serverButton.title = running ? @"Stop Server" : @"Start Server";
   NSString *startup = RStudioStartupStatus();
   BOOL installed = ![startup isEqualToString:@"not-installed"];
   BOOL enabled = [startup isEqualToString:@"enabled"];
   self.serverButton.enabled = installed;
   self.startupButton.enabled = installed;
   setStatus(self.startupStatusLabel, @"RStudio Server Auto Startup: ", enabled ? @"Enabled" : ([startup isEqualToString:@"approval-required"] ? @"Needs Approval" : (installed ? @"Disabled" : @"Not Installed")), enabled);
   self.startupButton.title = enabled ? @"Disable Auto Startup" : @"Enable Auto Startup";
}

- (void)toggleServer:(id)sender
{
   [self refreshStatus];
   BOOL running = [self.serverStatusLabel.stringValue hasSuffix:@"Running"];
   NSString *tool = [RStudioServerBinPath() stringByAppendingPathComponent:@"rstudio-server"];
   NSString *quoted = [NSString stringWithFormat:@"'%@'", [tool stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
   NSString *command = [NSString stringWithFormat:@"%@ %@", quoted, running ? @"stop" : @"start"];
   command = [command stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
   command = [command stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
   NSAppleScript *script = [[NSAppleScript alloc] initWithSource:[NSString stringWithFormat:
      @"do shell script \"%@\" with administrator privileges", command]];
   NSDictionary *error = nil;
   if (![script executeAndReturnError:&error] && [error[NSAppleScriptErrorNumber] integerValue] != -128)
      [self showError:[NSError errorWithDomain:@"org.rstudio.RStudioServer" code:3
         userInfo:@{NSLocalizedDescriptionKey:error[NSAppleScriptErrorMessage] ?: @"Administrator authorization failed."}]];
   [self refreshStatus];
}

- (void)toggleStartup:(id)sender
{
   if ([RStudioStartupStatus() isEqualToString:@"enabled"])
      [self disableStartup:sender];
   else
      [self enableStartup:sender];
}

- (void)showError:(NSError *)error
{
   NSAlert *alert = [NSAlert new];
   alert.messageText = @"RStudio Server could not complete the request";
   alert.informativeText = error.localizedDescription ?: @"Check the application installation and try again.";
   [alert runModal];
}

- (void)enableStartup:(id)sender
{
   NSError *error = nil;
   BOOL enabled = RStudioChangeStartup(YES, &error);
   [self refreshStatus];
   if ([RStudioStartupStatus() isEqualToString:@"approval-required"])
   {
      NSAlert *alert = [NSAlert new];
      alert.messageText = @"Allow RStudio Server to start in the background";
      alert.informativeText = @"Open System Settings > Login Items and allow RStudio Server under background items. macOS requires administrator approval before the Server can start, including at boot.";
      [alert addButtonWithTitle:@"Open System Settings"];
      [alert addButtonWithTitle:@"Later"];
      if ([alert runModal] == NSAlertFirstButtonReturn)
         [SMAppService openSystemSettingsLoginItems];
   }
   else if (!enabled)
      [self showError:error];
}

- (void)disableStartup:(id)sender
{
   NSError *error = nil;
   if (!RStudioChangeStartup(NO, &error))
      [self showError:error];
   [self refreshStatus];
}

- (void)showAccounts:(id)sender
{
   if (!self.accountsController) self.accountsController = [ServerAccountsController new];
   [self.accountsController showWindow:nil];
}

- (void)showEnvironment:(id)sender
{
   if (!self.environmentController) self.environmentController = [ServerEnvironmentController new];
   [self.environmentController showWindow:nil];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification
{
   [self refreshStatus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
   self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 220)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
      backing:NSBackingStoreBuffered defer:NO];
   self.window.title = @"RStudio Server Manager";
   self.serverStatusLabel = [NSTextField labelWithString:@""];
   self.serverStatusLabel.frame = NSMakeRect(24, 160, 350, 28);
   self.serverStatusLabel.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
   [self.window.contentView addSubview:self.serverStatusLabel];
   self.serverButton = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleServer:)];
   self.serverButton.frame = NSMakeRect(385, 156, 150, 34);
   [self.window.contentView addSubview:self.serverButton];
   self.startupStatusLabel = [NSTextField labelWithString:@""];
   self.startupStatusLabel.frame = NSMakeRect(24, 105, 350, 28);
   self.startupStatusLabel.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
   [self.window.contentView addSubview:self.startupStatusLabel];
   self.startupButton = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleStartup:)];
   self.startupButton.frame = NSMakeRect(385, 101, 150, 34);
   [self.window.contentView addSubview:self.startupButton];
   NSButton *admin = [NSButton buttonWithTitle:@"Admin Info…" target:self action:@selector(showAccounts:)];
   admin.frame = NSMakeRect(24, 35, 245, 36);
   [self.window.contentView addSubview:admin];
   NSButton *environment = [NSButton buttonWithTitle:@"R Environment…" target:self action:@selector(showEnvironment:)];
   environment.frame = NSMakeRect(285, 35, 250, 36);
   [self.window.contentView addSubview:environment];
   [self refreshStatus];
   [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refreshStatus) userInfo:nil repeats:YES];
   [self.window center];
   [self.window makeKeyAndOrderFront:nil];
   [NSApp activateIgnoringOtherApps:YES];

}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
   return YES;
}
@end

static void installMenus(ServerAppDelegate *delegate)
{
   NSMenu *menuBar = [NSMenu new];
   NSMenuItem *applicationItem = [NSMenuItem new];
   [menuBar addItem:applicationItem];
   NSMenu *applicationMenu = [[NSMenu alloc] initWithTitle:@"RStudio Server Manager"];
   [applicationMenu addItemWithTitle:@"About RStudio Server Manager" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
   [applicationMenu addItem:NSMenuItem.separatorItem];
   [applicationMenu addItemWithTitle:@"Quit RStudio Server Manager" action:@selector(terminate:) keyEquivalent:@"q"];
   applicationItem.submenu = applicationMenu;

   NSMenuItem *editItem = [NSMenuItem new];
   NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
   [editMenu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
   [editMenu addItem:NSMenuItem.separatorItem];
   [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
   [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
   [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
   [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
   editItem.submenu = editMenu;
   [menuBar addItem:editItem];

   NSMenuItem *helpItem = [NSMenuItem new];
   NSMenu *helpMenu = [[NSMenu alloc] initWithTitle:@"Help"];
   NSMenuItem *accounts = [helpMenu addItemWithTitle:@"Admin Info…" action:@selector(showAccounts:) keyEquivalent:@""];
   accounts.target = delegate;
   helpItem.submenu = helpMenu;
   [menuBar addItem:helpItem];
   NSApp.mainMenu = menuBar;
   NSApp.helpMenu = helpMenu;
}

int main(int argc, const char *argv[])
{
   @autoreleasepool
   {
      if (argc > 1 && strcmp(argv[1], "--shared-library-help") == 0)
      {
         if (argc != 6)
         {
            fprintf(stderr, "Usage: RStudioServerManager --shared-library-help homebrew|conda OPERATION USER VERSION_OR_PREFIX\n");
            return 2;
         }
         NSString *error = nil;
         NSString *commands = RStudioSharedLibraryCommands(
            [NSString stringWithUTF8String:argv[2]], [NSString stringWithUTF8String:argv[3]],
            [NSString stringWithUTF8String:argv[4]], [NSString stringWithUTF8String:argv[5]], &error);
         if (!commands) { fprintf(stderr, "%s\n", error.UTF8String); return 1; }
         printf("%s", commands.UTF8String);
         return 0;
      }
      if (argc == 4 && strcmp(argv[1], "--validate-network") == 0)
      {
         NSString *error = RStudioValidateNetwork([NSString stringWithUTF8String:argv[2]], [NSString stringWithUTF8String:argv[3]]);
         if (error) fprintf(stderr, "%s\n", error.UTF8String);
         return error ? 1 : 0;
      }
      if (argc == 2 && strcmp(argv[1], "--service-status") == 0)
      {
         puts(RStudioStartupStatus().UTF8String);
         return 0;
      }
      if (argc == 2 && strcmp(argv[1], "--version") == 0)
      {
         puts([[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] UTF8String]);
         return 0;
      }
      if (argc != 1) { fprintf(stderr, "Unknown manager command.\n"); return 2; }
      NSApplication *app = [NSApplication sharedApplication];
      app.activationPolicy = NSApplicationActivationPolicyRegular;
      ServerAppDelegate *delegate = [ServerAppDelegate new];
      app.delegate = delegate;
      installMenus(delegate);
      [app run];
   }
   return 0;
}
