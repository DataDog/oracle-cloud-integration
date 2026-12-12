package client

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/objectstorage"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
)

// okResponse builds a canned Datadog API response with the given status code.
func okResponse(status int) *http.Response {
	return &http.Response{StatusCode: status, Body: io.NopCloser(bytes.NewBufferString(""))}
}

func TestNewDatadogHTTPClientDisablesKeepAlives(t *testing.T) {
	httpClient := newDatadogHTTPClient()
	transport, ok := httpClient.Transport.(*http.Transport)
	assert.True(t, ok)
	assert.True(t, transport.DisableKeepAlives)
	assert.NotNil(t, transport.Proxy)
}

// swapOSClient injects fake as the object-storage client and returns a restore func.
func swapOSClient(fake objectStorageAPI) func() {
	orig := newObjectStorageClientFunc
	newObjectStorageClientFunc = func() (objectStorageAPI, error) { return fake, nil }
	return func() { newObjectStorageClientFunc = orig }
}

// Tier 2: the retryable-failure contract for the forward path.
func TestSendMessageBackfillTriggeredOn5xx(t *testing.T) {
	cases := []struct {
		name         string
		code         int
		wantBackfill bool
	}{
		{"2xx no backfill", 202, false},
		{"4xx no backfill", 400, false},
		{"403 no backfill", 403, false},
		{"500 backfill", 500, true},
		{"502 backfill", 502, true},
		{"599 backfill", 599, true},
	}

	const payload = `{"message":"test"}`
	const intakeURL = "https://x/api/v2/logs"

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var called bool
			var gotMessage []byte
			var gotURL string
			orig := handleRetryableErrorPayload
			handleRetryableErrorPayload = func(_ context.Context, message []byte, url string) {
				called, gotMessage, gotURL = true, message, url
			}
			defer func() { handleRetryableErrorPayload = orig }()

			c, _ := getTestDatadogClient()
			c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(tc.code), nil)

			_ = c.SendMessageToDatadog(context.TODO(), []byte(payload), intakeURL)

			assert.Equal(t, tc.wantBackfill, called)
			if tc.wantBackfill {
				assert.Equal(t, []byte(payload), gotMessage)
				assert.Equal(t, intakeURL, gotURL)
			}
		})
	}
}

func TestSendMessageRetriesTransportError(t *testing.T) {
	var persisted bool
	orig := handleRetryableErrorPayload
	handleRetryableErrorPayload = func(context.Context, []byte, string) { persisted = true }
	defer func() { handleRetryableErrorPayload = orig }()

	c, _ := getTestDatadogClient()
	mockClient := c.client.(*MockAPIClient)
	mockClient.On("CallAPI", mock.Anything).
		Return((*http.Response)(nil), io.ErrUnexpectedEOF).Once()
	mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil).Once()

	err := c.SendMessageToDatadog(context.TODO(), []byte(`{}`), "https://x/api/v2/logs")
	assert.NoError(t, err)
	assert.False(t, persisted)
	mockClient.AssertNumberOfCalls(t, "CallAPI", 2)
}

func TestSendMessagePersistsTransportErrorAfterRetry(t *testing.T) {
	var gotMessage []byte
	var gotURL string
	orig := handleRetryableErrorPayload
	handleRetryableErrorPayload = func(_ context.Context, message []byte, url string) {
		gotMessage, gotURL = message, url
	}
	defer func() { handleRetryableErrorPayload = orig }()

	c, _ := getTestDatadogClient()
	mockClient := c.client.(*MockAPIClient)
	mockClient.On("CallAPI", mock.Anything).
		Return((*http.Response)(nil), io.ErrUnexpectedEOF).Twice()

	payload := []byte(`{"message":"test"}`)
	const intakeURL = "https://x/api/v2/logs"
	err := c.SendMessageToDatadog(context.TODO(), payload, intakeURL)

	assert.ErrorIs(t, err, io.ErrUnexpectedEOF)
	assert.Equal(t, payload, gotMessage)
	assert.Equal(t, intakeURL, gotURL)
	mockClient.AssertNumberOfCalls(t, "CallAPI", 2)
}

func TestSendMessageRetriesRequestTimeout(t *testing.T) {
	var persisted bool
	orig := handleRetryableErrorPayload
	handleRetryableErrorPayload = func(context.Context, []byte, string) { persisted = true }
	defer func() { handleRetryableErrorPayload = orig }()

	c, _ := getTestDatadogClient()
	mockClient := c.client.(*MockAPIClient)
	mockClient.On("CallAPI", mock.Anything).Return(okResponse(http.StatusRequestTimeout), nil).Once()
	mockClient.On("CallAPI", mock.Anything).Return(okResponse(http.StatusAccepted), nil).Once()

	err := c.SendMessageToDatadog(context.TODO(), []byte(`{}`), "https://x/api/v2/logs")
	assert.NoError(t, err)
	assert.False(t, persisted)
	mockClient.AssertNumberOfCalls(t, "CallAPI", 2)
}

func TestSendMessagePersistsRequestTimeoutAfterRetry(t *testing.T) {
	var persisted bool
	orig := handleRetryableErrorPayload
	handleRetryableErrorPayload = func(context.Context, []byte, string) { persisted = true }
	defer func() { handleRetryableErrorPayload = orig }()

	c, _ := getTestDatadogClient()
	mockClient := c.client.(*MockAPIClient)
	mockClient.On("CallAPI", mock.Anything).Return(okResponse(http.StatusRequestTimeout), nil).Twice()

	err := c.SendMessageToDatadog(context.TODO(), []byte(`{}`), "https://x/api/v2/logs")
	assert.Error(t, err)
	assert.True(t, persisted)
	mockClient.AssertNumberOfCalls(t, "CallAPI", 2)
}

// fakeObjectStorage implements objectStorageAPI for tests. It covers both the
// write path (HeadBucket/PutObject) and the backfill read path
// (ListObjects/GetObject/DeleteObject), recording calls for assertions.
type fakeObjectStorage struct {
	// mu guards the recorded slices, which backfill's worker pool appends to
	// concurrently (GetObject/DeleteObject run from multiple goroutines).
	mu sync.Mutex

	// write path
	headErr  error // non-nil => bucket treated as missing
	putErr   error
	putCalls []objectstorage.PutObjectRequest

	// backfill read path
	objects      []string          // names returned by ListObjects; PutObject appends
	contents     map[string][]byte // name -> bytes returned by GetObject
	listErr      error
	getErr       error
	getErrFor    map[string]error // per-object GetObject errors
	deleteErr    error
	deletedNames []string
}

// payloadPuts returns the PutObject calls that wrote payloads, excluding cursors.
func (f *fakeObjectStorage) payloadPuts() []objectstorage.PutObjectRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	var puts []objectstorage.PutObjectRequest
	for _, req := range f.putCalls {
		if !strings.HasPrefix(*req.ObjectName, backfillCursorPrefix) {
			puts = append(puts, req)
		}
	}
	return puts
}

// cursorPuts returns the names of the cursor objects written, in order.
func (f *fakeObjectStorage) cursorPuts() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	var names []string
	for _, req := range f.putCalls {
		if strings.HasPrefix(*req.ObjectName, backfillCursorPrefix) {
			names = append(names, *req.ObjectName)
		}
	}
	return names
}

func (f *fakeObjectStorage) GetNamespace(context.Context, objectstorage.GetNamespaceRequest) (objectstorage.GetNamespaceResponse, error) {
	ns := "test-namespace"
	return objectstorage.GetNamespaceResponse{Value: &ns}, nil
}

func (f *fakeObjectStorage) HeadBucket(context.Context, objectstorage.HeadBucketRequest) (objectstorage.HeadBucketResponse, error) {
	return objectstorage.HeadBucketResponse{}, f.headErr
}

func (f *fakeObjectStorage) PutObject(_ context.Context, req objectstorage.PutObjectRequest) (objectstorage.PutObjectResponse, error) {
	f.mu.Lock()
	f.putCalls = append(f.putCalls, req)
	if f.putErr == nil && req.ObjectName != nil {
		f.objects = append(f.objects, *req.ObjectName)
	}
	f.mu.Unlock()
	return objectstorage.PutObjectResponse{}, f.putErr
}

// ListObjects honors Prefix, Start (inclusive) and End (exclusive) and returns
// names in lexicographic order, like OCI. Deleted objects stay listed, so a
// deleteErr-free test still sees them; tests that care use deleteErr to model a
// retention rule.
func (f *fakeObjectStorage) ListObjects(_ context.Context, req objectstorage.ListObjectsRequest) (objectstorage.ListObjectsResponse, error) {
	if f.listErr != nil {
		return objectstorage.ListObjectsResponse{}, f.listErr
	}
	f.mu.Lock()
	names := append([]string(nil), f.objects...)
	f.mu.Unlock()
	sort.Strings(names)
	summaries := make([]objectstorage.ObjectSummary, 0, len(names))
	for _, name := range names {
		if req.Prefix != nil && !strings.HasPrefix(name, *req.Prefix) {
			continue
		}
		if req.Start != nil && name < *req.Start {
			continue
		}
		if req.End != nil && name >= *req.End {
			continue
		}
		summaries = append(summaries, objectstorage.ObjectSummary{Name: common.String(name)})
	}
	return objectstorage.ListObjectsResponse{ListObjects: objectstorage.ListObjects{Objects: summaries}}, nil
}

func (f *fakeObjectStorage) GetObject(_ context.Context, req objectstorage.GetObjectRequest) (objectstorage.GetObjectResponse, error) {
	if f.getErr != nil {
		return objectstorage.GetObjectResponse{}, f.getErr
	}
	if req.ObjectName != nil {
		if err := f.getErrFor[*req.ObjectName]; err != nil {
			return objectstorage.GetObjectResponse{}, err
		}
	}
	var data []byte
	if req.ObjectName != nil {
		data = f.contents[*req.ObjectName]
	}
	return objectstorage.GetObjectResponse{Content: io.NopCloser(bytes.NewReader(data))}, nil
}

func (f *fakeObjectStorage) DeleteObject(_ context.Context, req objectstorage.DeleteObjectRequest) (objectstorage.DeleteObjectResponse, error) {
	if req.ObjectName != nil {
		f.mu.Lock()
		f.deletedNames = append(f.deletedNames, *req.ObjectName)
		f.mu.Unlock()
	}
	return objectstorage.DeleteObjectResponse{}, f.deleteErr
}

// Tier 3: the persist flow inside handleRetryableErrorPayload (the write path).
func TestHandleRetryableErrorPayload(t *testing.T) {
	cases := []struct {
		name       string
		url        string
		headErr    error
		putErr     error
		wantPut    bool
		wantBucket string
	}{
		{"persists to logs bucket when it exists", "https://x/api/v2/logs", nil, nil, true, "dd-logs-backfill"},
		{"persists to metrics bucket when it exists", "https://x/api/v2/ocimetrics", nil, nil, true, "dd-metrics-backfill"},
		{"drops when bucket missing", "https://x/api/v2/logs", errors.New("404 not found"), nil, false, ""},
		{"skips unknown data type", "https://x/api/v2/unknown", nil, nil, false, ""},
		{"handles put error gracefully", "https://x/api/v2/ocimetrics", nil, errors.New("boom"), true, "dd-metrics-backfill"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fake := &fakeObjectStorage{headErr: tc.headErr, putErr: tc.putErr}
			defer swapOSClient(fake)()

			handleRetryableErrorPayload(context.TODO(), []byte(`{"k":"v"}`), tc.url)

			if tc.wantPut {
				assert.Len(t, fake.putCalls, 1)
				assert.Equal(t, tc.wantBucket, *fake.putCalls[0].BucketName)
			} else {
				assert.Empty(t, fake.putCalls)
			}
		})
	}
}

// The backfill drain loop: replay each object, delete on success, leave on failure.
func TestBackfill(t *testing.T) {
	const intakeURL = "https://x/api/v2/logs"

	t.Run("replays and deletes each object on success", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		fake := &fakeObjectStorage{
			objects:  []string{"a.json", "b.json"},
			contents: map[string][]byte{"a.json": []byte(`{"a":1}`), "b.json": []byte(`{"b":2}`)},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.ElementsMatch(t, []string{"a.json", "b.json"}, fake.deletedNames)
		// the bucket bytes actually reached the Datadog send
		assert.ElementsMatch(t, [][]byte{[]byte(`{"a":1}`), []byte(`{"b":2}`)}, mockClient.SentBodies)
		assert.Empty(t, fake.payloadPuts(), "replay must not re-bucket")
		assert.Equal(t, BackfillSummary{Replayed: 2, Cursor: "b.json~"}, summary)
	})

	t.Run("stops and leaves object when send fails after retry", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(500), nil)

		fake := &fakeObjectStorage{
			objects:  []string{"a.json"},
			contents: map[string][]byte{"a.json": []byte(`{"a":1}`)},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.Error(t, err)
		assert.Empty(t, fake.deletedNames, "a 5xx must leave the object in the bucket")
		assert.Empty(t, fake.payloadPuts(), "replay must not re-bucket on failure")
		assert.Zero(t, summary.Replayed)
	})

	t.Run("stops and leaves object on transport failure after retry", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).
			Return((*http.Response)(nil), io.ErrUnexpectedEOF).Twice()

		fake := &fakeObjectStorage{
			objects:  []string{"a.json"},
			contents: map[string][]byte{"a.json": []byte(`{"a":1}`)},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.ErrorIs(t, err, io.ErrUnexpectedEOF)
		assert.Empty(t, fake.deletedNames, "a transport failure must leave the object in the bucket")
		assert.Zero(t, summary.Dropped)
		mockClient.AssertNumberOfCalls(t, "CallAPI", 2)
	})

	t.Run("stops and leaves object on 408 after retry", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(http.StatusRequestTimeout), nil).Twice()

		fake := &fakeObjectStorage{
			objects:  []string{"a.json"},
			contents: map[string][]byte{"a.json": []byte(`{"a":1}`)},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.Error(t, err)
		assert.Empty(t, fake.deletedNames, "a 408 must leave the object in the bucket")
		assert.Zero(t, summary.Dropped)
		mockClient.AssertNumberOfCalls(t, "CallAPI", 2)
	})

	t.Run("drops the point on a non-408/429/5xx error and continues", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(400), nil)

		fake := &fakeObjectStorage{
			objects:  []string{"bad.json"},
			contents: map[string][]byte{"bad.json": []byte(`{"bad":1}`)},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err, "a non-408/429/5xx error drops the point, it does not stop the run")
		assert.Equal(t, []string{"bad.json"}, fake.deletedNames, "dropped object is deleted")
		assert.Equal(t, 1, summary.Dropped)
		assert.Zero(t, summary.Replayed)
	})

	t.Run("waits then retries on 429 and succeeds", func(t *testing.T) {
		orig := throttleBackoff
		throttleBackoff = 0
		defer func() { throttleBackoff = orig }()

		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(429), nil).Once()
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		fake := &fakeObjectStorage{
			objects:  []string{"a.json"},
			contents: map[string][]byte{"a.json": []byte(`{"a":1}`)},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Equal(t, []string{"a.json"}, fake.deletedNames)
		assert.Equal(t, 1, summary.Replayed)
	})

	t.Run("drains more objects than workers concurrently", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		const n = backfillConcurrency * 3
		objects := make([]string, 0, n)
		contents := make(map[string][]byte, n)
		for i := 0; i < n; i++ {
			name := fmt.Sprintf("obj-%02d.json", i)
			objects = append(objects, name)
			contents[name] = []byte(fmt.Sprintf(`{"i":%d}`, i))
		}
		fake := &fakeObjectStorage{objects: objects, contents: contents}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Equal(t, n, summary.Replayed)
		assert.Len(t, fake.deletedNames, n)
	})

	t.Run("counts delivered-but-not-deleted objects", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		fake := &fakeObjectStorage{
			objects:   []string{"a.json"},
			contents:  map[string][]byte{"a.json": []byte(`{"a":1}`)},
			deleteErr: errors.New("delete boom"),
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err, "a delete failure is non-fatal")
		assert.Equal(t, 1, summary.Replayed)
		assert.Equal(t, 1, summary.DeleteFailures)
	})

	t.Run("empty bucket is a no-op", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		fake := &fakeObjectStorage{}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Empty(t, fake.deletedNames)
		assert.Equal(t, BackfillSummary{}, summary)
	})

	t.Run("unrecognized intake url returns an error", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		fake := &fakeObjectStorage{}
		defer swapOSClient(fake)()

		_, err := c.Backfill(context.TODO(), "https://x/api/v2/unknown")
		assert.Error(t, err)
	})
}

// The replay cursor: objects that were sent but couldn't be deleted (e.g. under a
// retention rule) must not be sent again, and objects that weren't sent must be.
func TestBackfillCursor(t *testing.T) {
	const intakeURL = "https://x/api/v2/logs"

	newObjects := func(names ...string) ([]string, map[string][]byte) {
		contents := make(map[string][]byte, len(names))
		for _, name := range names {
			contents[name] = []byte(`{"name":"` + name + `"}`)
		}
		return names, contents
	}

	t.Run("does not resend objects that could not be deleted", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		objects, contents := newObjects("a.json", "b.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents, deleteErr: errors.New("retention rule")}
		defer swapOSClient(fake)()

		first, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Equal(t, 2, first.Replayed)
		assert.Equal(t, 2, first.DeleteFailures)
		assert.Equal(t, "b.json~", first.Cursor)

		second, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Zero(t, second.Replayed, "objects behind the cursor are not resent")
		assert.Empty(t, second.Cursor, "an unchanged cursor is not rewritten")
		assert.Len(t, mockClient.SentBodies, 2)
		assert.Equal(t, []string{backfillCursorPrefix + "b.json~"}, fake.cursorPuts())
	})

	t.Run("resumes from the existing cursor and supersedes it", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		objects, contents := newObjects("a.json", "b.json", "c.json")
		objects = append(objects, backfillCursorPrefix+"b.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Equal(t, 2, summary.Replayed)
		assert.ElementsMatch(t, [][]byte{contents["b.json"], contents["c.json"]}, mockClient.SentBodies)
		assert.Equal(t, "c.json~", summary.Cursor)
		assert.Contains(t, fake.deletedNames, backfillCursorPrefix+"b.json", "superseded cursor is deleted")
	})

	t.Run("puts the cursor at the oldest object that was not sent", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		objects, contents := newObjects("a.json", "b.json", "c.json", "d.json")
		fake := &fakeObjectStorage{
			objects:   objects,
			contents:  contents,
			getErrFor: map[string]error{"b.json": errors.New("read boom"), "d.json": errors.New("read boom")},
		}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Equal(t, 2, summary.Skipped)
		assert.Equal(t, "b.json", summary.Cursor)
	})

	t.Run("puts the cursor at the object that stopped the run", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(503), nil)

		objects, contents := newObjects("a.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.Error(t, err)
		assert.Equal(t, "a.json", summary.Cursor)
	})

	t.Run("dropped objects do not hold the cursor back", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		c.client.(*MockAPIClient).On("CallAPI", mock.Anything).Return(okResponse(400), nil)

		objects, contents := newObjects("a.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents, deleteErr: errors.New("retention rule")}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Equal(t, 1, summary.Dropped)
		assert.Equal(t, "a.json~", summary.Cursor)
	})

	t.Run("stops handing out objects before the deadline", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		objects, contents := newObjects("a.json", "b.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents}
		defer swapOSClient(fake)()

		// The deadline is already inside the stop margin, so nothing is handed out.
		ctx, cancel := context.WithTimeout(context.TODO(), backfillStopMargin/2)
		defer cancel()

		summary, err := c.Backfill(ctx, intakeURL)
		assert.NoError(t, err)
		assert.Empty(t, mockClient.SentBodies)
		assert.Equal(t, "a.json", summary.Cursor)
	})

	t.Run("falls back to the default budget without a deadline", func(t *testing.T) {
		orig := backfillDefaultBudget
		backfillDefaultBudget = -time.Second
		defer func() { backfillDefaultBudget = orig }()

		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)
		mockClient.On("CallAPI", mock.Anything).Return(okResponse(202), nil)

		objects, contents := newObjects("a.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents}
		defer swapOSClient(fake)()

		summary, err := c.Backfill(context.TODO(), intakeURL)
		assert.NoError(t, err)
		assert.Empty(t, mockClient.SentBodies)
		assert.Equal(t, "a.json", summary.Cursor)
	})

	t.Run("fails closed when the cursor cannot be read", func(t *testing.T) {
		c, _ := getTestDatadogClient()
		mockClient := c.client.(*MockAPIClient)

		objects, contents := newObjects("a.json")
		fake := &fakeObjectStorage{objects: objects, contents: contents, listErr: errors.New("list boom")}
		defer swapOSClient(fake)()

		_, err := c.Backfill(context.TODO(), intakeURL)
		assert.ErrorContains(t, err, "failed to read cursor")
		assert.Empty(t, mockClient.SentBodies)
	})
}

func TestNextCursor(t *testing.T) {
	assert.Equal(t, "b.json", nextCursor([]string{"d.json", "b.json"}, "e.json", true))
	assert.Equal(t, "e.json~", nextCursor(nil, "e.json", true))
	assert.Equal(t, "", nextCursor(nil, "e.json", false))
	assert.Equal(t, "", nextCursor(nil, "", true))
	// The past-the-end cursor sorts after the object and before any later one.
	assert.Greater(t, "20261212T153045.123456789.json~", "20261212T153045.123456789.json")
	assert.Less(t, "20261212T153045.123456789.json~", "20261212T153045.123456790.json")
}
