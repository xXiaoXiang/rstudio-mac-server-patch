/* Copyright (C) 2026 by Posit Software, PBC
 * Licensed under the GNU Affero General Public License, version 3. */
#import <Cocoa/Cocoa.h>

NSString *RStudioSharedLibraryCommands(NSString *source, NSString *operation,
                                      NSString *username, NSString *value,
                                      NSString **error);
@interface ServerLibraryController : NSWindowController <NSTextFieldDelegate>
- (instancetype)initWithUsername:(NSString *)username;
@end
