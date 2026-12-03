/* Licensed under the GNU Affero General Public License, version 3. */
#import "ServerPaths.h"

NSString *RStudioServerBundlePath(void) { return @"/Applications/RStudioServer.app"; }
NSString *RStudioServerBinPath(void)
{
   return [RStudioServerBundlePath() stringByAppendingPathComponent:@"Contents/Resources/app/bin"];
}
NSString *RStudioManagerTool(NSString *name)
{
   NSString *manager = @"/Library/Application Support/RStudioServer/Manager/bin";
   return [manager stringByAppendingPathComponent:name];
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

static NSString *shellQuote(NSString *value)
{
   return [NSString stringWithFormat:@"'%@'", [value stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

BOOL RStudioRunAsAdministrator(NSString *action, NSString **output, NSError **error)
{
   NSString *tool;
   NSString *argument;
   if ([action isEqualToString:@"start"] || [action isEqualToString:@"stop"])
   {
      tool = [RStudioServerBinPath() stringByAppendingPathComponent:@"rstudio-server"];
      argument = action;
   }
   else if ([action isEqualToString:@"enable-startup"] || [action isEqualToString:@"disable-startup"])
   {
      tool = [RStudioServerBundlePath() stringByAppendingPathComponent:@"Contents/MacOS/RStudioServer"];
      argument = [action isEqualToString:@"enable-startup"] ? @"--enable-service" : @"--disable-service";
   }
   else
   {
      if (error) *error = [NSError errorWithDomain:@"org.rstudio.RStudioServerManager" code:2
         userInfo:@{NSLocalizedDescriptionKey:@"Unknown service operation."}];
      return NO;
   }
   NSString *command = [NSString stringWithFormat:@"cd / && %@ %@ 2>&1", shellQuote(tool), shellQuote(argument)];
   command = [command stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
   command = [command stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
   NSString *source = [NSString stringWithFormat:@"do shell script \"%@\" with administrator privileges", command];
   NSDictionary *scriptError = nil;
   NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
   NSAppleEventDescriptor *result = [script executeAndReturnError:&scriptError];
   if (output) *output = result.stringValue ?: scriptError[NSAppleScriptErrorMessage] ?: @"";
   if (!result && error)
      *error = [NSError errorWithDomain:@"org.rstudio.RStudioServerManager"
         code:[scriptError[NSAppleScriptErrorNumber] integerValue]
         userInfo:@{NSLocalizedDescriptionKey:scriptError[NSAppleScriptErrorMessage] ?: @"Administrator operation failed."}];
   return result != nil;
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
   NSString *operation = enabled ? @"--enable-service" : @"--disable-service";
   int result = runServiceHost(operation, &message);
   // Exit 3 means macOS registered the item but still requires explicit
   // approval in Login Items. The UI guides the user to that setting.
   if (enabled && result == 3) return YES;
   if (result != 0 && error)
      *error = [NSError errorWithDomain:@"org.rstudio.RStudioServerManager" code:result
         userInfo:@{NSLocalizedDescriptionKey:message.length ? message : @"The background service operation failed."}];
   return result == 0;
}
