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
@property(strong) NSSegmentedControl *sectionSelector;
@property(strong) NSView *panelHost;
@property(strong) ServerAccountsController *accountsController;
@property(strong) ServerEnvironmentController *environmentController;
@property NSInteger activeSection;
@property NSLayoutConstraint *panelHeightConstraint;
@property NSStackView *mainStack;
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
   NSString *output = nil;
   NSError *error = nil;
   if (!RStudioRunAsAdministrator(running ? @"stop" : @"start", &output, &error))
      [self showError:error];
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
   if (error.code == -128) return;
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
   if (!enabled && error.code == -128) return;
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
   if (!RStudioChangeStartup(NO, &error) && error.code != -128)
      [self showError:error];
   [self refreshStatus];
}

- (void)showAccounts:(id)sender
{
   [self showPanel:0];
}

- (void)showEnvironment:(id)sender
{
   [self showPanel:1];
}

- (void)showPanel:(NSInteger)index
{
   if (index == self.activeSection) index = -1;
   self.activeSection = index;
   self.sectionSelector.selectedSegment = index;
   BOOL expanded = index >= 0;
   self.panelHost.hidden = !expanded;
   CGFloat height = expanded ? 800 : 210;
   [self.window setContentSize:NSMakeSize(760, height)];
   self.serverStatusLabel.frame = NSMakeRect(24, height - 40, 430, 28);
   self.serverButton.frame = NSMakeRect(575, height - 46, 160, 34);
   self.startupStatusLabel.frame = NSMakeRect(24, height - 84, 430, 28);
   self.startupButton.frame = NSMakeRect(575, height - 90, 160, 34);
   self.sectionSelector.frame = NSMakeRect(24, height - 140, 712, 32);
   self.panelHost.frame = NSMakeRect(24, 8, 712, expanded ? 620 : 0);
   [self.window.contentView layoutSubtreeIfNeeded];
   if (!expanded) return;
   NSViewController *controller = index == 0 ? (NSViewController *)self.accountsController : (NSViewController *)self.environmentController;
   if (!controller)
   {
      controller = index == 0 ? (NSViewController *)[ServerAccountsController new] : (NSViewController *)[ServerEnvironmentController new];
      if (index == 0) self.accountsController = (ServerAccountsController *)controller;
      else self.environmentController = (ServerEnvironmentController *)controller;
   }
   for (NSView *subview in self.panelHost.subviews) [subview removeFromSuperview];
   NSView *panel = controller.view;
   panel.frame = self.panelHost.bounds;
   panel.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
   [self.panelHost addSubview:panel];
}

- (void)sectionChanged:(id)sender { [self showPanel:self.sectionSelector.selectedSegment]; }

- (void)applicationDidBecomeActive:(NSNotification *)notification
{
   [self refreshStatus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
   self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 210)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
      backing:NSBackingStoreBuffered defer:NO];
   self.window.title = @"RStudio Server Manager";
   self.serverStatusLabel = [NSTextField labelWithString:@""];
   self.serverStatusLabel.frame = NSMakeRect(24, 170, 430, 28);
   self.serverStatusLabel.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
   [self.window.contentView addSubview:self.serverStatusLabel];
   self.serverButton = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleServer:)];
   self.serverButton.frame = NSMakeRect(575, 166, 160, 34);
   [self.window.contentView addSubview:self.serverButton];
   self.startupStatusLabel = [NSTextField labelWithString:@""];
   self.startupStatusLabel.frame = NSMakeRect(24, 126, 430, 28);
   self.startupStatusLabel.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
   [self.window.contentView addSubview:self.startupStatusLabel];
   self.startupButton = [NSButton buttonWithTitle:@"" target:self action:@selector(toggleStartup:)];
   self.startupButton.frame = NSMakeRect(575, 122, 160, 34);
   [self.window.contentView addSubview:self.startupButton];
   self.sectionSelector = [[NSSegmentedControl alloc] initWithFrame:NSMakeRect(24, 70, 712, 32)];
   self.sectionSelector.segmentCount = 2;
   [self.sectionSelector setLabel:@"Admin Info" forSegment:0];
   [self.sectionSelector setLabel:@"R Environment" forSegment:1];
   self.sectionSelector.target = self;
   self.sectionSelector.action = @selector(sectionChanged:);
   self.sectionSelector.selectedSegment = -1;
   [self.window.contentView addSubview:self.sectionSelector];
   self.panelHost = [[NSView alloc] initWithFrame:NSMakeRect(24, 8, 712, 0)];
   self.panelHost.hidden = YES;
   self.panelHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
   [self.window.contentView addSubview:self.panelHost];
   [self refreshStatus];
   [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refreshStatus) userInfo:nil repeats:YES];
   [self.window center];
   [self showPanel:-1];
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
   NSMenuItem *accounts = [helpMenu addItemWithTitle:@"Admin Info" action:@selector(showAccounts:) keyEquivalent:@""];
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
         puts(RSTUDIO_MANAGER_VERSION);
         return 0;
      }
      if (argc != 1) { fprintf(stderr, "Unknown manager command.\n"); return 2; }
      NSApplication *app = [NSApplication sharedApplication];
      app.activationPolicy = NSApplicationActivationPolicyAccessory;
      ServerAppDelegate *delegate = [ServerAppDelegate new];
      app.delegate = delegate;
      installMenus(delegate);
      [app run];
   }
   return 0;
}
