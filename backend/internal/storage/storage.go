// Package storage puts profile pictures in an S3-compatible bucket (MinIO).
package storage

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"

	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"

	"github.com/pavanyewale/manmokale/backend/internal/config"
)

var ErrDisabled = errors.New("storage is not configured")

type Store struct {
	client *minio.Client
	bucket string
	public string // <public_url>/<bucket>/
	create bool
}

// New returns nil (uploads disabled) when no endpoint is configured.
func New(c config.Storage) (*Store, error) {
	if c.Endpoint == "" {
		return nil, nil
	}
	if c.Bucket == "" || c.PublicURL == "" {
		return nil, fmt.Errorf("storage: bucket and public_url are required")
	}
	cl, err := minio.New(c.Endpoint, &minio.Options{
		Creds:  credentials.NewStaticV4(c.AccessKey, c.SecretKey, ""),
		Secure: c.UseSSL,
	})
	if err != nil {
		return nil, err
	}
	return &Store{client: cl, bucket: c.Bucket, public: c.PublicURL + "/" + c.Bucket + "/", create: c.CreateBucket}, nil
}

// PublicBase is the URL prefix for object keys ("" when disabled).
func (s *Store) PublicBase() string {
	if s == nil {
		return ""
	}
	return s.public
}

// PutAvatar stores an image under a fresh unguessable key and returns the key.
func (s *Store) PutAvatar(ctx context.Context, userID string, data []byte, contentType, ext string) (string, error) {
	return s.PutImage(ctx, "avatars", userID, data, contentType, ext)
}

// PutImage stores an image under <prefix>/<user>/<random><ext> and returns the key.
func (s *Store) PutImage(ctx context.Context, prefix, userID string, data []byte, contentType, ext string) (string, error) {
	if s == nil {
		return "", ErrDisabled
	}
	b := make([]byte, 12)
	_, _ = rand.Read(b)
	key := fmt.Sprintf("%s/%s/%s%s", prefix, userID, hex.EncodeToString(b), ext)
	_, err := s.client.PutObject(ctx, s.bucket, key, bytes.NewReader(data), int64(len(data)), minio.PutObjectOptions{
		ContentType:  contentType,
		CacheControl: "public, max-age=31536000, immutable", // a new picture gets a new key
	})
	return key, err
}

// PutFile streams size bytes from r under <prefix>/<user>/<random><ext>
// (chat videos and voice notes, too big to hold in memory) and returns the key.
func (s *Store) PutFile(ctx context.Context, prefix, userID string, r io.Reader, size int64, contentType, ext string) (string, error) {
	if s == nil {
		return "", ErrDisabled
	}
	b := make([]byte, 12)
	_, _ = rand.Read(b)
	key := fmt.Sprintf("%s/%s/%s%s", prefix, userID, hex.EncodeToString(b), ext)
	_, err := s.client.PutObject(ctx, s.bucket, key, r, size, minio.PutObjectOptions{
		ContentType:  contentType,
		CacheControl: "public, max-age=31536000, immutable",
	})
	return key, err
}

func (s *Store) Remove(ctx context.Context, key string) error {
	if s == nil || key == "" {
		return nil
	}
	return s.client.RemoveObject(ctx, s.bucket, key, minio.RemoveObjectOptions{})
}

// Check verifies the bucket is reachable (used at startup for a clear log
// line). With create_bucket it makes a missing bucket, readable by anyone.
func (s *Store) Check(ctx context.Context) error {
	if s == nil {
		return nil
	}
	ok, err := s.client.BucketExists(ctx, s.bucket)
	if err != nil {
		return err
	}
	if ok {
		return nil
	}
	if !s.create {
		return fmt.Errorf("bucket %q does not exist", s.bucket)
	}
	if err := s.client.MakeBucket(ctx, s.bucket, minio.MakeBucketOptions{}); err != nil {
		return err
	}
	return s.client.SetBucketPolicy(ctx, s.bucket, PublicReadPolicy(s.bucket))
}

// PublicReadPolicy lets anyone GET objects (not list them): keys are unguessable.
func PublicReadPolicy(bucket string) string {
	return `{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"AWS":["*"]},` +
		`"Action":["s3:GetObject"],"Resource":["arn:aws:s3:::` + bucket + `/*"]}]}`
}
