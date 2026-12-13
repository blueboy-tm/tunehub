#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
// Fixed development smoke test, not a general-purpose eval interface.
NSString *THPythonSmoke(void);
NSString *THPythonHTTPSSmoke(void);
NSString *THPythonSoundCloudSmoke(void);
NSString *THQuickJSSmoke(void);
NSString *THPythonQuickJSSmoke(void);
NSString *THPythonEJSSmoke(void);
// Read-only, offline inventory from the running bundled interpreter.
NSString *THPythonEngineInventory(void);
// Metadata-only extraction; the URL is passed as data, never Python source.
NSString *THPythonExtract(NSString *url);
NS_ASSUME_NONNULL_END
