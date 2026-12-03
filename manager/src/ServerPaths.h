/* Licensed under the GNU Affero General Public License, version 3. */
#import <Foundation/Foundation.h>

NSString *RStudioServerBundlePath(void);
NSString *RStudioServerBinPath(void);
NSString *RStudioManagerTool(NSString *name);
NSString *RStudioStartupStatus(void);
BOOL RStudioChangeStartup(BOOL enabled, NSError **error);
BOOL RStudioRunAsAdministrator(NSString *action, NSString **output, NSError **error);
