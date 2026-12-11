#ifndef RUNNER_WIFI_BRIDGE_H_
#define RUNNER_WIFI_BRIDGE_H_

#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_result.h>

// Returns false for methods not handled by the WLAN bridge.
bool HandleWifiMethod(const flutter::MethodCall<flutter::EncodableValue>& call,
                      flutter::MethodResult<flutter::EncodableValue>& result);

#endif  // RUNNER_WIFI_BRIDGE_H_
