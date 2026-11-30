/* Licensed under the GNU Affero General Public License, version 3. */
#import "ServerPaths.h"

NSString *RStudioServerBundlePath(void) { return @"/Applications/RStudioServer.app"; }
NSString *RStudioServerBinPath(void)
{
   return [RStudioServerBundlePath() stringByAppendingPathComponent:@"Contents/Resources/app/bin"];
}
NSString *RStudioManagerTool(NSString *name)
{
   return [[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Resources/app/bin"]
      stringByAppendingPathComponent:name];
}

static int runServiceHost(NSString *argument, NSString **output)
{
   NSString *host = [RStudioServerBundlePath() stringByAppendingPathComponent:@"Contents/MacOS/RStudioServer"];
   if (![NSFileManager.defaultManager isExecutableFileAtPath:host])
   {
      if (output) *output = @"Install RStudio Server Base or the full package first.";
      return 127;
   }
   NSTask *task = [NSTask new];
   task.executableURL = [NSURL fileURLWithPath:host];
   task.arguments = @[argument];
   NSPipe *pipe = [NSPipe pipe];
   task.standardOutput = pipe;
   task.standardError = pipe;
   NSError *error = nil;
   if (![task launchAndReturnError:&error])
   {
      if (output) *output = error.localizedDescription;
      return 1;
   }
   NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
   [task waitUntilExit];
   if (output) *output = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
   return task.terminationStatus;
}

NSString *RStudioStartupStatus(void)
{
   NSString *status = nil;
   int result = runServiceHost(@"--service-status", &status);
   if (result == 127) return @"not-installed";
   return result == 0 ? status : @"unavailable";
}

BOOL RStudioChangeStartup(BOOL enabled, NSError **error)
{
   NSString *message = nil;
   int result = runServiceHost(enabled ? @"--enable-service" : @"--disable-service", &message);
   if (result != 0 && result != 3 && error)
      *error = [NSError errorWithDomain:@"org.rstudio.RStudioServerManager" code:result
         userInfo:@{NSLocalizedDescriptionKey:message ?: @"The service operation failed."}];
   return result == 0 || result == 3;
}
