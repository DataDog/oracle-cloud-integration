package client

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	datadog "github.com/DataDog/datadog-api-client-go/v2/api/datadog"
	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/common/auth"
	"github.com/oracle/oci-go-sdk/v65/objectstorage"
)

var cache *DatadogClient

type apiClient interface {
	CallAPI(req *http.Request) (*http.Response, error)
	PrepareRequest(ctx context.Context, path string, method string, postBody interface{}, headerParams map[string]string, queryParams url.Values, formParams url.Values, fileName *datadog.FormFile) (*http.Request, error)
}

type DatadogClient struct {
	client      apiClient
	apiKey      string
	vaultRegion string
	secretOCID  string
}

// SendMessageToDatadog sends a message to Datadog (the forward path). extraHeaders
// are merged into the request headers and can be used to pass caller-specific
// metadata (e.g. "Dd-Oci-Tenancy-Id"). A 403 triggers an API-key refresh and one
// retry (handled in send). Transport failures and 408 responses are retried once.
// After retries are exhausted, transport failures, 408s, and 5xx responses are
// persisted to the backfill bucket (best-effort; does not change the returned error).
func (client *DatadogClient) SendMessageToDatadog(ctx context.Context, message []byte, url string, extraHeaders ...map[string]string) error {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	status, err := client.send(ctx, message, url, extraHeaders...)
	if isTransportError(err) || status == http.StatusRequestTimeout {
		log.Printf("retryable error sending to Datadog, retrying once: status=%d error=%v", status, err)
		status, err = client.send(ctx, message, url, extraHeaders...)
	}
	if err != nil && (isTransportError(err) || status == http.StatusRequestTimeout || status >= 500 && status < 600) {
		handleRetryableErrorPayload(ctx, message, url)
	}
	return err
}

// replaySend sends a payload read back from a backfill bucket. Unlike
// SendMessageToDatadog it never re-persists on failure because the payload is
// already in the bucket. The HTTP status and error let the caller decide whether
// to retain or drop the object.
func (client *DatadogClient) replaySend(ctx context.Context, message []byte, url string, extraHeaders ...map[string]string) (int, error) {
	return client.send(ctx, message, url, extraHeaders...)
}

// send performs the HTTP send with a single 403 API-key-refresh retry. It does
// not persist on failure; callers decide what to do with the result.
func (client *DatadogClient) send(ctx context.Context, message []byte, url string, extraHeaders ...map[string]string) (int, error) {
	status, err := client.sendMessage(ctx, message, url, extraHeaders...)
	if err != nil && status == http.StatusForbidden {
		if refreshErr := client.refreshAPIKey(ctx); refreshErr != nil {
			return status, refreshErr
		}
		status, err = client.sendMessage(ctx, message, url, extraHeaders...)
	}
	return status, err
}

type transportError struct {
	err error
}

func (e *transportError) Error() string {
	return e.err.Error()
}

func (e *transportError) Unwrap() error {
	return e.err
}

func isTransportError(err error) bool {
	var target *transportError
	return errors.As(err, &target)
}

func (client *DatadogClient) sendMessage(ctx context.Context, message []byte, url string, extraHeaders ...map[string]string) (int, error) {
	apiHeaders := map[string]string{
		"Content-Encoding": "gzip",
		"Content-Type":     "application/json",
		"DD-API-KEY":       client.apiKey,
	}
	for _, h := range extraHeaders {
		for k, v := range h {
			apiHeaders[k] = v
		}
	}
	fmt.Printf("Uncompressed payload size=%.2fKB\n", float64(len(message))/1024.0)
	req, err := client.client.PrepareRequest(ctx, url, http.MethodPost, message, apiHeaders, nil, nil, nil)
	if err != nil {
		// Building the request failed before it ever reached Datadog — return 0
		// (no HTTP status) so callers don't mistake this for a Datadog 5xx.
		return 0, err
	}

	resp, err := client.client.CallAPI(req)
	if err != nil {
		return 0, &transportError{err: err}
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		log.Printf("Error: Received non-200 response from Datadog: %d", resp.StatusCode)
		body, err := datadog.ReadBody(resp)
		if err == nil {
			log.Printf("Error response body: %s", string(body))
		}
		return resp.StatusCode, errors.New("failed to send message to Datadog")
	}
	return resp.StatusCode, nil
}

func newDatadogHTTPClient() *http.Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.DisableKeepAlives = true
	return &http.Client{Transport: transport}
}

func NewDatadogClient() (DatadogClient, error) {
	if cache != nil {
		return *cache, nil
	}
	secretOCID := os.Getenv("API_KEY_SECRET_OCID")
	homeRegion := os.Getenv("HOME_REGION")
	if secretOCID == "" || homeRegion == "" {
		return DatadogClient{}, errors.New("missing one of the required environment variables: API_KEY_SECRET_OCID, HOME_REGION")
	}

	configuration := datadog.NewConfiguration()
	configuration.HTTPClient = newDatadogHTTPClient()
	configuration.RetryConfiguration.EnableRetry = true
	client := datadog.NewAPIClient(configuration)

	cache = &DatadogClient{
		client:      client,
		secretOCID:  secretOCID,
		vaultRegion: homeRegion,
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel() // releases resources if fetchAPIKeyFromVault completes before timeout elapses
	apiKey, err := cache.fetchAPIKeyFromVault(ctx)
	if err != nil {
		return DatadogClient{}, err
	}
	cache.apiKey = apiKey
	return *cache, nil
}

func NewDatadogClientWithSite() (DatadogClient, string, error) {
	site := os.Getenv("DD_SITE")
	if site == "" {
		return DatadogClient{}, "", errors.New("missing required environment variable DD_SITE")
	}
	client, err := NewDatadogClient()
	return client, site, err
}

// IntakeURL builds the Datadog intake URL for the given host prefix (e.g.
// "cloudplatform-intake", "http-intake.logs", "ocimetrics-intake") and API path
// (e.g. "/api/v2/logs"). site is the value resolved from DD_SITE by the caller.
//
// When CUSTOM_DD_SITE is set, it provides the full host base that follows the
// (dashed) prefix; the prefix's dots become dashes so the whole host stays under
// a single wildcard certificate (e.g. *.mrf.datadoghq.com) without provisioning a
// per-customer certificate:
//
//	{prefix-with-dashes}-{CUSTOM_DD_SITE}{path}
//
// e.g. CUSTOM_DD_SITE=customerA.mrf.datadoghq.com:
//
//	cloudplatform-intake-customerA.mrf.datadoghq.com/api/v2/cloudchanges
//	http-intake-logs-customerA.mrf.datadoghq.com/api/v2/logs
//
// Otherwise the standard dot-joined form is used:
//
//	{prefix}.{DD_SITE}{path}
func IntakeURL(prefix, path, site string) string {
	if custom := strings.TrimSpace(os.Getenv("CUSTOM_DD_SITE")); custom != "" {
		// CUSTOM_DD_SITE is a host base, not a URL. Strip any scheme a user may
		// have pasted (e.g. "https://...") and any trailing slashes so the result
		// is a well-formed host, not a malformed URL.
		custom = strings.TrimPrefix(custom, "https://")
		custom = strings.TrimPrefix(custom, "http://")
		custom = strings.Trim(custom, "/")
		dashed := strings.ReplaceAll(prefix, ".", "-")
		return fmt.Sprintf("https://%s-%s%s", dashed, custom, path)
	}
	return fmt.Sprintf("https://%s.%s%s", prefix, site, path)
}

func NewDatadogClientWithTenancyAndSite() (DatadogClient, string, string, error) {
	tenancyOCID := os.Getenv("TENANCY_OCID")
	if tenancyOCID == "" {
		return DatadogClient{}, "", "", errors.New("missing required environment variable TENANCY_OCID")
	}
	client, site, err := NewDatadogClientWithSite()
	return client, tenancyOCID, site, err
}

// handleRetryableErrorPayload persists a payload after a transport failure, 408,
// or 5xx response so it can be replayed later. The bucket is expected to already exist
// (provisioned out-of-band). Persistence is best-effort and never changes the
// error returned to the caller.
var handleRetryableErrorPayload = func(ctx context.Context, message []byte, intakeURL string) {
	bucket, err := backfillBucketName(intakeURL)
	if err != nil {
		log.Printf("retryable payload dropped: %v", err)
		return
	}

	osClient, err := newObjectStorageClientFunc()
	if err != nil {
		log.Printf("retryable payload dropped: failed to create object storage client: %v", err)
		return
	}

	namespace, err := getNamespace(ctx, osClient)
	if err != nil {
		log.Printf("retryable payload dropped: failed to resolve object storage namespace: %v", err)
		return
	}

	if !bucketExists(ctx, osClient, namespace, bucket) {
		log.Printf("retryable payload dropped: backfill bucket %q does not exist", bucket)
		return
	}

	objectName := backfillObjectName()
	if err := putObject(ctx, osClient, namespace, bucket, objectName, message); err != nil {
		log.Printf("retryable payload dropped: failed to write object %q to bucket %q: %v", objectName, bucket, err)
		return
	}
	log.Printf("retryable payload persisted to bucket %q as object %q", bucket, objectName)
}

// backfillBucketName maps a Datadog intake URL to the backfill bucket for that
// data type, returning an error if the type cannot be determined.
func backfillBucketName(intakeURL string) (string, error) {
	switch {
	case strings.Contains(intakeURL, "/api/v2/ocimetrics"):
		return "dd-metrics-backfill", nil
	case strings.Contains(intakeURL, "/api/v2/cloudchanges"):
		return "dd-events-backfill", nil
	case strings.Contains(intakeURL, "/api/v2/logs"):
		return "dd-logs-backfill", nil
	default:
		return "", fmt.Errorf("unrecognized intake url %q", intakeURL)
	}
}

// objectStorageAPI is the subset of the OCI Object Storage client used to persist
// backfill payloads. *objectstorage.ObjectStorageClient satisfies it; tests inject
// a fake via newObjectStorageClientFunc.
type objectStorageAPI interface {
	GetNamespace(ctx context.Context, request objectstorage.GetNamespaceRequest) (objectstorage.GetNamespaceResponse, error)
	HeadBucket(ctx context.Context, request objectstorage.HeadBucketRequest) (objectstorage.HeadBucketResponse, error)
	PutObject(ctx context.Context, request objectstorage.PutObjectRequest) (objectstorage.PutObjectResponse, error)
	ListObjects(ctx context.Context, request objectstorage.ListObjectsRequest) (objectstorage.ListObjectsResponse, error)
	GetObject(ctx context.Context, request objectstorage.GetObjectRequest) (objectstorage.GetObjectResponse, error)
	DeleteObject(ctx context.Context, request objectstorage.DeleteObjectRequest) (objectstorage.DeleteObjectResponse, error)
}

// newObjectStorageClientFunc is a seam allowing tests to inject a fake client.
var newObjectStorageClientFunc = newObjectStorageClient

// newObjectStorageClient builds an Object Storage client using Resource Principal
// authentication, mirroring the pattern in vault.go. The client is explicitly
// pinned to the function's own region (taken from the resource principal) so that
// every bucket operation targets that region's Object Storage endpoint, and thus
// that region's bucket.
func newObjectStorageClient() (objectStorageAPI, error) {
	rp, err := auth.ResourcePrincipalConfigurationProvider()
	if err != nil {
		return nil, fmt.Errorf("failed to create resource principal provider: %w", err)
	}

	osClient, err := objectstorage.NewObjectStorageClientWithConfigurationProvider(rp)
	if err != nil {
		return nil, fmt.Errorf("failed to create object storage client: %w", err)
	}

	region, err := rp.Region()
	if err != nil {
		return nil, fmt.Errorf("failed to determine function region: %w", err)
	}
	osClient.SetRegion(region)

	retryPolicy := common.DefaultRetryPolicy()
	osClient.SetCustomClientConfiguration(common.CustomClientConfiguration{RetryPolicy: &retryPolicy})

	return &osClient, nil
}

// getNamespace returns the tenancy's Object Storage namespace.
func getNamespace(ctx context.Context, osClient objectStorageAPI) (string, error) {
	resp, err := osClient.GetNamespace(ctx, objectstorage.GetNamespaceRequest{})
	if err != nil {
		return "", err
	}
	if resp.Value == nil {
		return "", errors.New("object storage returned an empty namespace")
	}

	return *resp.Value, nil
}

// bucketExists reports whether the named bucket exists in the namespace. A
// non-nil HeadBucket error (e.g. 404) is treated as "does not exist".
func bucketExists(ctx context.Context, osClient objectStorageAPI, namespace, bucket string) bool {
	_, err := osClient.HeadBucket(ctx, objectstorage.HeadBucketRequest{
		NamespaceName: common.String(namespace),
		BucketName:    common.String(bucket),
	})
	return err == nil
}

// putObject writes the payload to the bucket under the given object name.
func putObject(ctx context.Context, osClient objectStorageAPI, namespace, bucket, objectName string, data []byte) error {
	_, err := osClient.PutObject(ctx, objectstorage.PutObjectRequest{
		NamespaceName: common.String(namespace),
		BucketName:    common.String(bucket),
		ObjectName:    common.String(objectName),
		ContentLength: common.Int64(int64(len(data))),
		PutObjectBody: io.NopCloser(bytes.NewReader(data)),
	})
	return err
}

// backfillObjectName builds a timestamped object key for a failed payload.
func backfillObjectName() string {
	return fmt.Sprintf("%s.json", time.Now().UTC().Format("20060102T150405.000000000"))
}

// throttleBackoff is how long to wait before retrying a replay that was throttled
// (429). It is a var so tests can set it to zero.
var throttleBackoff = 5 * time.Second

// backfillTrigger is the control message hubmanager sends to invoke backfill mode.
type backfillTrigger struct {
	BackfillMode string `json:"backfill_mode"`
}

// IsBackfillTrigger reports whether the invocation input is the backfill control
// message {"backfill_mode":"true"} rather than normal telemetry to forward.
func IsBackfillTrigger(raw []byte) bool {
	var t backfillTrigger
	return json.Unmarshal(raw, &t) == nil && t.BackfillMode == "true"
}

// BackfillSummary reports what a backfill run accomplished, so the outcome is
// visible in the function's response and not only in logs.
type BackfillSummary struct {
	Replayed       int // objects delivered to Datadog (whether or not the delete then succeeded)
	Skipped        int // objects that could not be read; left in place for the next run
	Dropped        int // objects rejected with a non-transport/408/429/5xx error; deleted and skipped
	DeleteFailures int // objects delivered but not deleted; skipped next run via the cursor
	// Cursor is the object name the next run resumes from, set only when this run
	// wrote a new cursor.
	Cursor string
}

// String renders the summary for inclusion in the function response.
func (s BackfillSummary) String() string {
	return fmt.Sprintf("replayed=%d skipped=%d dropped=%d delete_failures=%d cursor=%q",
		s.Replayed, s.Skipped, s.Dropped, s.DeleteFailures, s.Cursor)
}

// backfillConcurrency bounds how many objects are replayed in parallel during a
// single run. Kept modest to limit pressure on OCI Object Storage and the Datadog
// intake — higher values increase the chance of throttling (429s).
const backfillConcurrency = 5

const (
	// backfillCursorPrefix namespaces the cursor objects in the backfill bucket. A
	// cursor object is named backfillCursorPrefix + <object name to resume from>,
	// and is skipped when replaying.
	backfillCursorPrefix = "_cursor/"

	// cursorPastSuffix turns a payload name into a cursor that sorts just after it
	// (and before any later payload), used when a run handled every listed object.
	cursorPastSuffix = "~"
)

var (
	// backfillStopMargin is how long before the invocation deadline a run stops
	// handing out new objects, leaving time for in-flight sends and the cursor write.
	backfillStopMargin = 30 * time.Second

	// backfillDefaultBudget bounds how long a run hands out objects when the context
	// carries no deadline. hubmanager sets the function timeout to 300s.
	backfillDefaultBudget = 270 * time.Second
)

// Backfill replays this region's backfill bucket for the given intake URL,
// starting at the newest cursor, sending each stored batch to Datadog and deleting
// it on success. Objects are processed oldest-first by a bounded pool of
// backfillConcurrency workers.
//
// A run ends when the listing is exhausted, shortly before the invocation
// deadline, or when a transport/408/429/5xx replay error cancels it (those objects
// stay for the next run). A replay that fails with any other status is a bad
// point: the object is dropped (deleted) and the run continues.
//
// Deleting a replayed object can fail, e.g. under a bucket retention rule, so the
// run also records a cursor: a new object named after the oldest object that was
// not sent (a retryable failure, a read failure, a send aborted by cancellation,
// or the first object not handed out before the deadline). The next run lists from
// that cursor, so objects that were sent but could not be deleted are not sent
// again. It returns a BackfillSummary of what happened, also on error.
func (client *DatadogClient) Backfill(ctx context.Context, intakeURL string, extraHeaders ...map[string]string) (BackfillSummary, error) {
	bucket, err := backfillBucketName(intakeURL)
	if err != nil {
		return BackfillSummary{}, err
	}
	log.Printf("backfill: invoked with backfill_mode=true for bucket %q", bucket)

	osClient, err := newObjectStorageClientFunc()
	if err != nil {
		return BackfillSummary{}, fmt.Errorf("backfill: failed to create object storage client: %w", err)
	}

	namespace, err := getNamespace(ctx, osClient)
	if err != nil {
		return BackfillSummary{}, fmt.Errorf("backfill: failed to resolve object storage namespace: %w", err)
	}

	// Fail closed: replaying without the cursor would resend every object that was
	// sent but couldn't be deleted.
	startCursor, err := latestCursor(ctx, osClient, namespace, bucket)
	if err != nil {
		return BackfillSummary{}, fmt.Errorf("backfill: failed to read cursor in bucket %q: %w", bucket, err)
	}

	// The cursor is written with the parent context so a fatal cancellation of the
	// run doesn't also prevent recording how far it got.
	parentCtx := ctx

	// Cancelable so the first unrecoverable replay failure stops the run: the
	// producer stops feeding and in-flight sends abort, leaving their objects in
	// the bucket for the next run.
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()

	// handoutCtx additionally stops the producer shortly before the deadline.
	handoutCtx, stopHandout := context.WithDeadline(ctx, handoutDeadline(ctx))
	defer stopHandout()

	var (
		mu       sync.Mutex
		summary  BackfillSummary
		fatalErr error
		notSent  []string
	)
	markFatal := func(err error) {
		mu.Lock()
		if fatalErr == nil {
			fatalErr = err
		}
		mu.Unlock()
		cancel()
	}
	markNotSent := func(name string) {
		mu.Lock()
		notSent = append(notSent, name)
		mu.Unlock()
	}

	names := make(chan string)
	var wg sync.WaitGroup
	for i := 0; i < backfillConcurrency; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for name := range names {
				data, err := getObject(ctx, osClient, namespace, bucket, name)
				if err != nil {
					markNotSent(name)
					if ctx.Err() != nil {
						return // run canceled; the failure isn't a real skip
					}
					log.Printf("backfill: failed to read object %q, skipping: %v", name, err)
					mu.Lock()
					summary.Skipped++
					mu.Unlock()
					continue
				}

				if status, err := client.replayWithRetry(ctx, data, intakeURL, extraHeaders...); err != nil {
					if ctx.Err() != nil {
						markNotSent(name)
						return // run already canceled; leave this object for the next run
					}
					if isTransportError(err) || status == http.StatusRequestTimeout || status == http.StatusTooManyRequests || (status >= 500 && status < 600) {
						// Datadog can't take it right now (transport, timeout, throttling, or server error).
						// Leave the object in place and stop the run; hubmanager will
						// invoke again shortly.
						markNotSent(name)
						markFatal(fmt.Errorf("backfill: replay failed for object %q, stopping run: %w", name, err))
						return
					}
					// Any other error (e.g. a rejected/bad payload) isn't going to
					// succeed on retry, so drop the point and continue.
					log.Printf("backfill: dropping object %q after non-retryable replay error: %v", name, err)
					if derr := deleteObject(ctx, osClient, namespace, bucket, name); derr != nil {
						log.Printf("backfill: failed to delete dropped object %q: %v", name, derr)
					}
					mu.Lock()
					summary.Dropped++
					mu.Unlock()
					continue
				}
				mu.Lock()
				summary.Replayed++
				mu.Unlock()

				if err := deleteObject(ctx, osClient, namespace, bucket, name); err != nil {
					// Delivered but not deleted (e.g. a retention rule): the cursor
					// moves past it, so the next run doesn't send it again.
					log.Printf("backfill: delivered but failed to delete object %q: %v", name, err)
					mu.Lock()
					summary.DeleteFailures++
					mu.Unlock()
				}
			}
		}()
	}

	// Producer: page through the payload objects from the cursor onwards and hand
	// their names to the workers, stopping early if the run is canceled or the
	// hand-out deadline passes.
	var (
		listErr    error
		lastListed string
		listedAll  bool
	)
	req := objectstorage.ListObjectsRequest{
		NamespaceName: common.String(namespace),
		BucketName:    common.String(bucket),
	}
	if startCursor != "" {
		req.Start = common.String(startCursor)
	}
producer:
	for {
		resp, err := osClient.ListObjects(ctx, req)
		if err != nil {
			if ctx.Err() == nil { // don't report a cancellation-induced list error
				listErr = fmt.Errorf("backfill: failed to list objects in bucket %q: %w", bucket, err)
				// Nothing from this page on was handed out, so resume here next run.
				if req.Start != nil {
					markNotSent(*req.Start)
				}
			}
			break
		}
		for _, obj := range resp.Objects {
			if obj.Name == nil {
				continue
			}
			name := *obj.Name
			if strings.HasPrefix(name, backfillCursorPrefix) {
				continue
			}
			if handoutCtx.Err() != nil {
				markNotSent(name)
				break producer
			}
			select {
			case names <- name:
				lastListed = name
			case <-handoutCtx.Done():
				markNotSent(name)
				break producer
			}
		}
		if resp.NextStartWith == nil || *resp.NextStartWith == "" {
			listedAll = true
			break
		}
		req.Start = resp.NextStartWith
	}
	close(names)
	wg.Wait()

	if next := nextCursor(notSent, lastListed, listedAll); next != "" && next > startCursor {
		if err := putObject(parentCtx, osClient, namespace, bucket, backfillCursorPrefix+next, nil); err != nil {
			log.Printf("backfill: failed to write cursor %q: %v", next, err)
		} else {
			summary.Cursor = next
			// Best-effort: the previous cursor is superseded. Under a retention rule
			// this fails and the bucket's lifecycle policy expires it later.
			if startCursor != "" {
				if err := deleteObject(parentCtx, osClient, namespace, bucket, backfillCursorPrefix+startCursor); err != nil {
					log.Printf("backfill: failed to delete superseded cursor %q: %v", startCursor, err)
				}
			}
		}
	}

	if fatalErr != nil {
		return summary, fatalErr
	}
	return summary, listErr
}

// handoutDeadline is when a run stops handing out new objects: backfillStopMargin
// before the context deadline, or backfillDefaultBudget from now without one.
func handoutDeadline(ctx context.Context) time.Time {
	if deadline, ok := ctx.Deadline(); ok {
		return deadline.Add(-backfillStopMargin)
	}
	return time.Now().Add(backfillDefaultBudget)
}

// nextCursor is the object name the next run should resume from: the oldest
// object this run did not send, or, if every listed object was handled, a name
// just past the last one. It returns "" when the run can't advance the cursor.
func nextCursor(notSent []string, lastListed string, listedAll bool) string {
	if len(notSent) > 0 {
		return slices.Min(notSent)
	}
	if listedAll && lastListed != "" {
		return lastListed + cursorPastSuffix
	}
	return ""
}

// latestCursor returns the object name stored in the bucket's newest cursor, or ""
// when the bucket has no cursor. Cursor names sort in replay order, so the newest
// cursor is the greatest name under backfillCursorPrefix.
func latestCursor(ctx context.Context, osClient objectStorageAPI, namespace, bucket string) (string, error) {
	req := objectstorage.ListObjectsRequest{
		NamespaceName: common.String(namespace),
		BucketName:    common.String(bucket),
		Prefix:        common.String(backfillCursorPrefix),
	}
	var latest string
	for {
		resp, err := osClient.ListObjects(ctx, req)
		if err != nil {
			return "", err
		}
		for _, obj := range resp.Objects {
			if obj.Name != nil && *obj.Name > latest {
				latest = *obj.Name
			}
		}
		if resp.NextStartWith == nil || *resp.NextStartWith == "" {
			break
		}
		req.Start = resp.NextStartWith
	}
	return strings.TrimPrefix(latest, backfillCursorPrefix), nil
}

// replayWithRetry sends a replayed payload, retrying once on failure. On a 429 it
// waits throttleBackoff before the retry. It returns the final HTTP status (so the
// caller can decide whether to stop the run or drop the point) and an error only if
// the retry also fails.
func (client *DatadogClient) replayWithRetry(ctx context.Context, data []byte, intakeURL string, extraHeaders ...map[string]string) (int, error) {
	status, err := client.replaySend(ctx, data, intakeURL, extraHeaders...)
	if err == nil {
		return status, nil
	}

	if status == http.StatusTooManyRequests {
		select {
		case <-time.After(throttleBackoff):
		case <-ctx.Done():
			return status, ctx.Err()
		}
	}

	return client.replaySend(ctx, data, intakeURL, extraHeaders...)
}

// getObject reads an object's contents from the bucket.
func getObject(ctx context.Context, osClient objectStorageAPI, namespace, bucket, objectName string) ([]byte, error) {
	resp, err := osClient.GetObject(ctx, objectstorage.GetObjectRequest{
		NamespaceName: common.String(namespace),
		BucketName:    common.String(bucket),
		ObjectName:    common.String(objectName),
	})
	if err != nil {
		return nil, err
	}
	defer resp.Content.Close()
	return io.ReadAll(resp.Content)
}

// deleteObject removes an object from the bucket.
func deleteObject(ctx context.Context, osClient objectStorageAPI, namespace, bucket, objectName string) error {
	_, err := osClient.DeleteObject(ctx, objectstorage.DeleteObjectRequest{
		NamespaceName: common.String(namespace),
		BucketName:    common.String(bucket),
		ObjectName:    common.String(objectName),
	})
	return err
}
