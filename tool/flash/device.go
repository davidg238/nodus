// Copyright (c) 2026 Ekorau LLC

package flash

import (
	"encoding/json"
	"os"

	"github.com/davidg238/porta/devsdk/provision"
)

// WiFi config keys (mirror jag's wifi group nesting).
const (
	wifiConfigKey = "wifi"
	wifiSSIDKey   = "wifi.ssid"
	wifiPSKKey    = "wifi.password"
)

// DeviceConfig is the firmware.config the flasher injects: a "wifi" group + the
// "porta" group (via devsdk/provision — do NOT hand-roll the porta keys).
func DeviceConfig(ssid, psk string, gw provision.Gateway) map[string]any {
	return map[string]any{
		wifiConfigKey:            map[string]any{wifiSSIDKey: ssid, wifiPSKKey: psk},
		provision.PortaConfigKey: gw.PortaConfig(),
	}
}

// WriteDeviceConfig marshals DeviceConfig to path (0600).
func WriteDeviceConfig(path, ssid, psk string, gw provision.Gateway) error {
	raw, err := json.MarshalIndent(DeviceConfig(ssid, psk, gw), "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, raw, 0o600)
}
