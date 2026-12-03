package core

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
)

var nativeUpdateServer = ""

var nativeProjectURL = ""

var nativeAppVersionPattern = regexp.MustCompile(`^\d+\.\d+\.\d+\+(\d+)$`)
var nativeInstallIDPattern = regexp.MustCompile(`^[0-9a-f]{32}$`)

type nativeNotice struct {
	Enabled bool   `json:"enabled"`
	Title   string `json:"title,omitempty"`
	Content string `json:"content,omitempty"`
	Level   string `json:"level,omitempty"`
	Popup   bool   `json:"popup,omitempty"`
}

type nativeAppConfig struct {
	PlayRequireLogin bool `json:"play_require_login"`
}

type nativeUpdate struct {
	Available bool   `json:"available"`
	Version   string `json:"version,omitempty"`
	URL       string `json:"url,omitempty"`
	Force     bool   `json:"force,omitempty"`
	Note      string `json:"note,omitempty"`
}

func nativeUpdateServers() []string {
	servers := []string{}
	for _, server := range strings.Split(nativeUpdateServer, ",") {
		if server = strings.TrimRight(strings.TrimSpace(server), "/"); server != "" {
			servers = append(servers, server)
		}
	}
	return servers
}

func nativeReleasePrefix() string {
	project := strings.TrimRight(strings.TrimSpace(nativeProjectURL), "/")
	if project == "" {
		return ""
	}
	return project + "/releases/"
}

func nativeAppBuildSlug() string { return "pingguo" }

func nativeAppBuildNumber(version string) (int, bool) {
	match := nativeAppVersionPattern.FindStringSubmatch(version)
	if match == nil {
		return 0, false
	}
	number, err := strconv.Atoi(match[1])
	return number, err == nil
}

func (engine *nativeEngine) installID() (string, error) {
	engine.installIDMu.Lock()
	defer engine.installIDMu.Unlock()
	path := filepath.Join(engine.directory, "install-id")
	if data, err := os.ReadFile(path); err == nil && nativeInstallIDPattern.Match(data) {
		return string(data), nil
	}
	buffer := make([]byte, 16)
	if _, err := rand.Read(buffer); err != nil {
		return "", err
	}
	id := hex.EncodeToString(buffer)
	if err := writeNativeCacheFile(path, []byte(id)); err != nil {
		return "", err
	}
	return id, nil
}

func (engine *nativeEngine) reportUsage(ctx context.Context, version string) error {
	if _, valid := nativeAppBuildNumber(version); !valid {
		return errors.New("应用版本号无效")
	}
	servers := nativeUpdateServers()
	if len(servers) == 0 {
		return nil
	}
	id, err := engine.installID()
	if err != nil {
		return err
	}
	payload, err := json.Marshal(map[string]string{"id": id, "version": version, "platform": runtime.GOOS, "build": nativeAppBuildSlug()})
	if err != nil {
		return err
	}
	for _, server := range servers {
		if err = engine.postUsage(ctx, server, payload); err == nil || ctx.Err() != nil {
			return err
		}
	}
	return err
}

func (engine *nativeEngine) postUsage(ctx context.Context, server string, payload []byte) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, server+"/v1/ping", bytes.NewReader(payload))
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/json")
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return err
	}
	response.Body.Close()
	if response.StatusCode/100 != 2 {
		return fmt.Errorf("使用统计失败：HTTP %d", response.StatusCode)
	}
	return nil
}

func (engine *nativeEngine) checkUpdate(ctx context.Context, version string) (nativeUpdate, error) {
	current, valid := nativeAppBuildNumber(version)
	if !valid {
		return nativeUpdate{}, errors.New("应用版本号无效")
	}
	servers := nativeUpdateServers()
	if len(servers) == 0 {
		return nativeUpdate{}, errors.New("这个安装包没有配置更新服务器，无法检查更新")
	}
	var latest nativeUpdate
	var err error
	for _, server := range servers {
		if latest, err = engine.fetchLatest(ctx, server); err == nil || ctx.Err() != nil {
			break
		}
	}
	if err != nil {
		return nativeUpdate{}, fmt.Errorf("更新服务器请求失败：%w", err)
	}
	// 服务端关闭版本提示后，整轮检查直接结束，不再比对版本号。
	if !latest.Available {
		return nativeUpdate{}, nil
	}
	number, valid := nativeAppBuildNumber(latest.Version)
	if !valid {
		return nativeUpdate{}, errors.New("更新服务器没有返回有效的版本号")
	}
	if number <= current {
		return nativeUpdate{}, nil
	}
	prefix := nativeReleasePrefix()
	if prefix == "" {
		return nativeUpdate{}, errors.New("这个安装包没有配置项目地址，无法确认新版本的发布页")
	}
	if !strings.HasPrefix(latest.URL, prefix) {
		return nativeUpdate{}, errors.New("更新服务器返回的发布页不属于本项目，已忽略")
	}
	return nativeUpdate{
		Available: true,
		Version:   latest.Version,
		URL:       latest.URL,
		Force:     latest.Force,
		Note:      latest.Note,
	}, nil
}

func (engine *nativeEngine) checkAppConfig(ctx context.Context) (nativeAppConfig, error) {
	servers := nativeUpdateServers()
	if len(servers) == 0 {
		return nativeAppConfig{}, errors.New("没有配置服务器")
	}
	var cfg nativeAppConfig
	var err error
	for _, server := range servers {
		if cfg, err = engine.fetchAppConfig(ctx, server); err == nil || ctx.Err() != nil {
			break
		}
	}
	return cfg, err
}

func (engine *nativeEngine) fetchAppConfig(ctx context.Context, server string) (nativeAppConfig, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, server+"/v1/config", nil)
	if err != nil {
		return nativeAppConfig{}, err
	}
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nativeAppConfig{}, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nativeAppConfig{}, fmt.Errorf("获取配置失败：HTTP %d", response.StatusCode)
	}
	var cfg nativeAppConfig
	return cfg, json.NewDecoder(io.LimitReader(response.Body, 16384)).Decode(&cfg)
}

func (engine *nativeEngine) checkNotice(ctx context.Context) (nativeNotice, error) {
	servers := nativeUpdateServers()
	if len(servers) == 0 {
		return nativeNotice{}, errors.New("这个安装包没有配置服务器，无法获取公告")
	}
	var notice nativeNotice
	var err error
	for _, server := range servers {
		if notice, err = engine.fetchNotice(ctx, server); err == nil || ctx.Err() != nil {
			break
		}
	}
	if err != nil {
		return nativeNotice{}, fmt.Errorf("公告请求失败：%w", err)
	}
	if !notice.Enabled {
		return nativeNotice{}, nil
	}
	return notice, nil
}

func (engine *nativeEngine) fetchNotice(ctx context.Context, server string) (nativeNotice, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, server+"/v1/notice", nil)
	if err != nil {
		return nativeNotice{}, err
	}
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nativeNotice{}, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nativeNotice{}, fmt.Errorf("获取公告失败：HTTP %d", response.StatusCode)
	}
	var notice nativeNotice
	return notice, json.NewDecoder(io.LimitReader(response.Body, 16384)).Decode(&notice)
}

func (engine *nativeEngine) fetchLatest(ctx context.Context, server string) (nativeUpdate, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, server+"/v1/latest", nil)
	if err != nil {
		return nativeUpdate{}, err
	}
	response, err := engine.downloader.client.Do(request)
	if err != nil {
		return nativeUpdate{}, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nativeUpdate{}, fmt.Errorf("检查更新失败：HTTP %d", response.StatusCode)
	}
	var latest nativeUpdate
	return latest, json.NewDecoder(io.LimitReader(response.Body, 4096)).Decode(&latest)
}
