package config

import (
	"os"

	"gopkg.in/yaml.v3"
)

// AppYAMLConfig represents optional local YAML configuration (e.g. config.yaml).
type AppYAMLConfig struct {
	Server struct {
		AdminAddr   string `yaml:"admin_addr"`
		MyPhotoAddr string `yaml:"myphoto_addr"`
	} `yaml:"server"`
	OSS struct {
		Key      string `yaml:"key"`
		Secret   string `yaml:"secret"`
		Endpoint string `yaml:"endpoint"`
		Bucket   string `yaml:"bucket"`
		Region         string `yaml:"region"`
		Prefix         string `yaml:"prefix"`
		DirectTransfer bool   `yaml:"direct_transfer"`
	} `yaml:"oss"`
	Postgres struct {
		DSN    string `yaml:"dsn"`
		Schema string `yaml:"schema"`
	} `yaml:"postgres"`
	Logto struct {
		Endpoint  string `yaml:"endpoint"`
		AppID     string `yaml:"app_id"`
		AppSecret string `yaml:"app_secret"`
		Resource  string `yaml:"resource"`
	} `yaml:"logto"`
}

// LoadYAMLConfig loads YAML configuration from path if present.
func LoadYAMLConfig(path string) (AppYAMLConfig, error) {
	var cfg AppYAMLConfig
	raw, err := os.ReadFile(path)
	if err != nil {
		return cfg, err
	}
	if err := yaml.Unmarshal(raw, &cfg); err != nil {
		return cfg, err
	}
	return cfg, nil
}
