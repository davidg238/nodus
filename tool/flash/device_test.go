// Copyright (c) 2026 Ekorau LLC

package flash

import (
	"encoding/json"
	"os"
	"testing"

	"github.com/davidg238/porta/devsdk/provision"
)

func TestDeviceConfigShape(t *testing.T) {
	gw, err := provision.ParseGateway("192.168.0.175:6969", 6969)
	if err != nil {
		t.Fatal(err)
	}
	cfg := DeviceConfig("test-ssid", "test-psk", gw)
	porta, ok := cfg["porta"].(map[string]any)
	if !ok || porta["gateway.host"] != "192.168.0.175" || porta["gateway.port"] != 6969 {
		t.Fatalf("porta group = %+v", cfg["porta"])
	}
	wifi, ok := cfg["wifi"].(map[string]any)
	if !ok || wifi["wifi.ssid"] != "test-ssid" || wifi["wifi.password"] != "test-psk" {
		t.Fatalf("wifi group = %+v", cfg["wifi"])
	}
}

func TestWriteDeviceConfigRoundTrips(t *testing.T) {
	gw, _ := provision.ParseGateway("host", 6969)
	path := t.TempDir() + "/device.json"
	if err := WriteDeviceConfig(path, "s", "p", gw); err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(path)
	var back map[string]any
	if err := json.Unmarshal(raw, &back); err != nil {
		t.Fatalf("not valid json: %v", err)
	}
	if _, ok := back["porta"]; !ok {
		t.Errorf("missing porta group: %s", raw)
	}
}
