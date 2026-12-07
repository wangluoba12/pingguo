package core

import (
	"context"
	"net/http"
	"net/url"
	"testing"
	"time"
)

func TestPlaybackPrefersLowestAvailableQuality(t *testing.T) {
	media := ProviderMedia{
		URL: "https://media.example/1080.m3u8", Quality: 1080,
		Variants: []ProviderMedia{
			{URL: "https://media.example/540.m3u8", Quality: 540},
			{URL: "https://media.example/720.m3u8", Quality: 720},
		},
	}
	low := nativePlaybackChoices(media, -1)
	if len(low.media) != 1 || low.media[0].Quality != 540 || len(low.qualities) != 3 {
		t.Fatalf("lowest quality must preserve alternatives: %#v", low)
	}
	high := nativePlaybackChoices(media, 0)
	if len(high.media) != 3 || high.media[0].Quality != 1080 {
		t.Fatalf("default must prefer highest quality: %#v", high)
	}
}

func TestPlaybackReopensUnreachableLoopback(t *testing.T) {
	ctx := context.Background()
	engine := &nativeEngine{downloader: &Downloader{}}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = stream.server.Close() })

	choice := nativePlaybackChoices(ProviderMedia{
		URL:      "https://media.example/index.m3u8",
		Playlist: "#EXTM3U\n#EXTINF:4,\nsegment.ts\n#EXT-X-ENDLIST",
	}, 0)
	before, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(before.Session) })
	if err := stream.server.Close(); err != nil {
		t.Fatal(err)
	}

	after, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { engine.nativeReleasePlayback(after.Session) })
	oldURL, _ := url.Parse(before.URL)
	newURL, _ := url.Parse(after.URL)
	if oldURL.Host == newURL.Host {
		t.Fatalf("播放继续使用失效端口 %s", oldURL.Host)
	}
	client := &http.Client{Timeout: time.Second}
	response, err := client.Get(after.URL)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatalf("新监听返回 HTTP %d", response.StatusCode)
	}
}
