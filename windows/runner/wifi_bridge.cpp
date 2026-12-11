#include "wifi_bridge.h"

#include <windows.h>
#include <wlanapi.h>
#include <objbase.h>

#include <algorithm>
#include <memory>
#include <string>
#include <vector>

#include "utils.h"

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Bytes = std::vector<uint8_t>;

struct WlanHandle {
  HANDLE handle = nullptr;
  ~WlanHandle() { if (handle) WlanCloseHandle(handle, nullptr); }
};
struct WlanFree {
  void operator()(void* value) const { if (value) WlanFreeMemory(value); }
};

std::string InterfaceId(const GUID& guid) {
  wchar_t value[40]{};
  return StringFromGUID2(guid, value, ARRAYSIZE(value)) ? Utf8FromUtf16(value) : "";
}

DWORD ReadConnection(HANDLE handle, const GUID& id, WLAN_CONNECTION_ATTRIBUTES* out) {
  DWORD size = 0;
  void* value = nullptr;
  const auto error = WlanQueryInterface(handle, &id, wlan_intf_opcode_current_connection,
                                        nullptr, &size, &value, nullptr);
  const std::unique_ptr<void, WlanFree> buffer(value);
  if (error != ERROR_SUCCESS) return error;
  if (!value || size < sizeof(*out)) return ERROR_INVALID_DATA;
  *out = *static_cast<WLAN_CONNECTION_ATTRIBUTES*>(value);
  return ERROR_SUCCESS;
}

Bytes Ssid(const WLAN_CONNECTION_ATTRIBUTES& connection) {
  const auto& ssid = connection.wlanAssociationAttributes.dot11Ssid;
  return Bytes(ssid.ucSSID, ssid.ucSSID + std::min<DWORD>(ssid.uSSIDLength, DOT11_SSID_MAX_LENGTH));
}

template<typename T>
const T* Field(const Map* map, const char* name) {
  if (!map) return nullptr;
  const auto it = map->find(Value(name));
  return it == map->end() ? nullptr : std::get_if<T>(&it->second);
}

std::wstring WideProfile(const std::string& value) {
  if (value.empty() || value.size() > WLAN_MAX_NAME_LENGTH * 4 ||
      value.find('\0') != std::string::npos) return {};
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                                         static_cast<int>(value.size()), nullptr, 0);
  if (length <= 0 || length >= WLAN_MAX_NAME_LENGTH) return {};
  std::wstring profile(length, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(),
                           static_cast<int>(value.size()), profile.data(), length)) return {};
  return profile;
}

void Error(flutter::MethodResult<Value>& result, DWORD code) {
  result.Error(code == ERROR_ACCESS_DENIED ? "wifi_access" : "wifi_windows",
               "Windows WLAN operation was not confirmed.", Value(static_cast<int64_t>(code)));
}
}  // namespace

bool HandleWifiMethod(const flutter::MethodCall<Value>& call,
                      flutter::MethodResult<Value>& result) {
  const auto& method = call.method_name();
  if (method != "wifiCurrent" && method != "wifiDisconnect" && method != "wifiConnect") return false;
  WlanHandle wifi;
  DWORD version = 0;
  DWORD error = WlanOpenHandle(2, nullptr, &version, &wifi.handle);
  if (error != ERROR_SUCCESS) { Error(result, error); return true; }
  WLAN_INTERFACE_INFO_LIST* raw = nullptr;
  error = WlanEnumInterfaces(wifi.handle, nullptr, &raw);
  const std::unique_ptr<WLAN_INTERFACE_INFO_LIST, WlanFree> list(raw);
  if (error != ERROR_SUCCESS || !list) {
    Error(result, error != ERROR_SUCCESS ? error : ERROR_INVALID_DATA);
    return true;
  }
  if (method == "wifiCurrent") {
    const auto* filter = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
    DWORD query_error = ERROR_SUCCESS;
    for (DWORD index = 0; index < list->dwNumberOfItems; ++index) {
      const auto& iface = list->InterfaceInfo[index];
      if (iface.isState != wlan_interface_state_connected) continue;
      const auto id = InterfaceId(iface.InterfaceGuid);
      if (filter && *filter != id) continue;
      WLAN_CONNECTION_ATTRIBUTES connection{};
      const auto read = ReadConnection(wifi.handle, iface.InterfaceGuid, &connection);
      if (read == ERROR_INVALID_STATE) continue;  // Link changed while enumerating.
      if (read != ERROR_SUCCESS) { query_error = read; continue; }
      result.Success(Value(Map{
          {Value("id"), Value(id)},
          {Value("ssid"), Value(Ssid(connection))},
          {Value("profile"), Value(Utf8FromUtf16(connection.strProfileName))},
          {Value("signal"), Value(static_cast<int32_t>(connection.wlanAssociationAttributes.wlanSignalQuality))},
      }));
      return true;
    }
    if (query_error == ERROR_SUCCESS) result.Success();
    else Error(result, query_error);
    return true;
  }

  const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
  const auto* id = Field<std::string>(args, "id");
  const auto* ssid = Field<Bytes>(args, "ssid");
  const auto* profile_name = Field<std::string>(args, "profile");
  if (!id || id->empty() || !ssid || ssid->size() > DOT11_SSID_MAX_LENGTH || !profile_name) {
    Error(result, ERROR_INVALID_PARAMETER);
    return true;
  }
  for (DWORD index = 0; index < list->dwNumberOfItems; ++index) {
    const auto& iface = list->InterfaceInfo[index];
    if (InterfaceId(iface.InterfaceGuid) != *id) continue;
    if (iface.isState == wlan_interface_state_connected) {
      WLAN_CONNECTION_ATTRIBUTES connection{};
      error = ReadConnection(wifi.handle, iface.InterfaceGuid, &connection);
      if (error != ERROR_SUCCESS) { Error(result, error); return true; }
      if (Ssid(connection) != *ssid || Utf8FromUtf16(connection.strProfileName) != *profile_name) {
        Error(result, ERROR_INVALID_STATE);
        return true;
      }
      error = method == "wifiDisconnect" ? WlanDisconnect(wifi.handle, &iface.InterfaceGuid, nullptr)
                                          : ERROR_SUCCESS;
    } else if (method == "wifiConnect" &&
               (iface.isState == wlan_interface_state_associating ||
                iface.isState == wlan_interface_state_authenticating ||
                iface.isState == wlan_interface_state_discovering)) {
      // Windows or the user may already be connecting. Don't replace it;
      // the caller verifies that the original SSID was actually restored.
      error = ERROR_SUCCESS;
    } else if (method == "wifiConnect") {
      const auto profile = WideProfile(*profile_name);
      if (profile.empty()) { Error(result, ERROR_INVALID_PARAMETER); return true; }
      WLAN_CONNECTION_PARAMETERS parameters{};
      parameters.wlanConnectionMode = wlan_connection_mode_profile;
      parameters.strProfile = profile.c_str();
      parameters.dot11BssType = dot11_BSS_type_any;
      error = WlanConnect(wifi.handle, &iface.InterfaceGuid, &parameters, nullptr);
    } else {
      error = ERROR_INVALID_STATE;
    }
    if (error == ERROR_SUCCESS) result.Success();
    else Error(result, error);
    return true;
  }
  Error(result, ERROR_NOT_FOUND);
  return true;
}
