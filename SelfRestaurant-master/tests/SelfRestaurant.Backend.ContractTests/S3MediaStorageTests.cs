using System.Net;
using Amazon.S3;
using Microsoft.Extensions.Configuration;
using SelfRestaurant.Gateway.Api.Infrastructure.Media;
using Xunit;

namespace SelfRestaurant.Backend.ContractTests;

public sealed class S3MediaStorageTests
{
    private static readonly S3MediaSettings Settings =
        new("viettable-media-test", "ap-southeast-1", new Uri("https://d111111abcdef8.cloudfront.net/"));

    [Theory]
    [InlineData("../a.png")]
    [InlineData("https://evil.test/a.jpg")]
    [InlineData("a.svg")]
    [InlineData("a?b.jpg")]
    public async Task Rejects_unsafe_keys_before_upload(string name)
    {
        var writer = new FakeWriter();
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            new S3DishMediaStorage(writer, Settings).SaveAsync(name, new MemoryStream([1]), null, CancellationToken.None));
        Assert.Empty(writer.Puts);
    }

    [Fact]
    public async Task Rejects_empty_and_oversized_media()
    {
        var writer = new FakeWriter();
        var storage = new S3DishMediaStorage(writer, Settings);
        await Assert.ThrowsAsync<InvalidOperationException>(() => storage.SaveAsync("a.png", new MemoryStream(), null, CancellationToken.None));
        await Assert.ThrowsAsync<InvalidOperationException>(() =>
            storage.SaveAsync("a.png", new MemoryStream(new byte[DishMediaUpload.MaxBytes + 1]), null, CancellationToken.None));
        Assert.Empty(writer.Puts);
    }

    [Fact]
    public async Task Upload_uses_immutable_key_and_returns_CDN_URL()
    {
        var writer = new FakeWriter();
        var storage = new S3DishMediaStorage(writer, Settings);
        var first = await storage.SaveAsync("pho-bo.webp", new MemoryStream([1, 2]), null, CancellationToken.None);
        var second = await storage.SaveAsync("pho-bo.webp", new MemoryStream([3, 4]), first, CancellationToken.None);
        Assert.NotEqual(first, second);
        Assert.StartsWith("https://d111111abcdef8.cloudfront.net/dishes/pho-bo-", second);
        Assert.EndsWith(".webp", second);
        Assert.Equal(2, writer.Puts.Count);
        var put = writer.Puts[1];
        Assert.Equal("viettable-media-test", put.Bucket);
        Assert.StartsWith("dishes/pho-bo-", put.Key);
        Assert.Equal("image/webp", put.ContentType);
        Assert.Contains("immutable", put.CacheControl);
        Assert.Equal(new byte[] { 3, 4 }, put.Bytes);
    }

    [Fact]
    public async Task Provider_errors_expose_status_only()
    {
        var writer = new FakeWriter { Fail = new AmazonS3Exception("bucket viettable-media-test secret detail") { StatusCode = HttpStatusCode.Forbidden } };
        var ex = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            new S3DishMediaStorage(writer, Settings).SaveAsync("a.png", new MemoryStream([1]), null, CancellationToken.None));
        Assert.Contains("HTTP 403", ex.Message);
        Assert.DoesNotContain("secret detail", ex.Message);
    }

    [Theory]
    [InlineData("Bad_Bucket", "ap-southeast-1", "https://cdn.example.com")]
    [InlineData("bucket.with.dots", "ap-southeast-1", "https://cdn.example.com")]
    [InlineData("viettable-media", "singapore", "https://cdn.example.com")]
    [InlineData("viettable-media", "ap-southeast-1", "http://cdn.example.com")]
    [InlineData("viettable-media", "ap-southeast-1", "https://cdn.example.com/path")]
    [InlineData("viettable-media", "ap-southeast-1", "https://user:pw@cdn.example.com")]
    [InlineData("viettable-media", "ap-southeast-1", "")]
    public void Invalid_config_fails_closed(string bucket, string region, string publicBase)
    {
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["MediaStorage:S3:Bucket"] = bucket, ["MediaStorage:S3:Region"] = region,
            ["MediaStorage:S3:PublicBaseUrl"] = publicBase
        }).Build();
        Assert.Throws<InvalidOperationException>(() => S3MediaSettings.FromConfiguration(config));
    }

    [Fact]
    public void Valid_config_is_accepted()
    {
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["MediaStorage:S3:Bucket"] = "viettable-media-123", ["MediaStorage:S3:Region"] = "ap-southeast-1",
            ["MediaStorage:S3:PublicBaseUrl"] = "https://d111111abcdef8.cloudfront.net"
        }).Build();
        var settings = S3MediaSettings.FromConfiguration(config);
        Assert.Equal("viettable-media-123", settings.Bucket);
        Assert.Equal("https://d111111abcdef8.cloudfront.net/", settings.PublicBaseUrl.AbsoluteUri);
        Assert.Null(settings.ServiceUrl);
        Assert.Equal("ap-southeast-1", settings.ClientConfig().RegionEndpoint.SystemName);
    }

    [Fact]
    public void Local_S3_compatible_endpoint_uses_path_style()
    {
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["MediaStorage:S3:Bucket"] = "viettable-media", ["MediaStorage:S3:Region"] = "ap-southeast-1",
            ["MediaStorage:S3:PublicBaseUrl"] = "https://media.example.com",
            ["MediaStorage:S3:ServiceUrl"] = "http://minio:9000"
        }).Build();
        var client = S3MediaSettings.FromConfiguration(config).ClientConfig();
        Assert.True(client.ForcePathStyle);
        Assert.Equal("http://minio:9000/", client.ServiceURL);
    }

    [Theory]
    [InlineData("ftp://minio:9000")]
    [InlineData("http://user:pw@minio:9000")]
    [InlineData("http://minio:9000/bucket")]
    [InlineData("minio:9000")]
    public void Invalid_service_url_fails_closed(string serviceUrl)
    {
        var config = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["MediaStorage:S3:Bucket"] = "viettable-media", ["MediaStorage:S3:Region"] = "ap-southeast-1",
            ["MediaStorage:S3:PublicBaseUrl"] = "https://media.example.com", ["MediaStorage:S3:ServiceUrl"] = serviceUrl
        }).Build();
        Assert.Throws<InvalidOperationException>(() => S3MediaSettings.FromConfiguration(config));
    }

    private sealed record Put(string Bucket, string Key, byte[] Bytes, string ContentType, string CacheControl);

    private sealed class FakeWriter : IS3ObjectWriter
    {
        public List<Put> Puts { get; } = [];
        public Exception? Fail { get; init; }
        public Task PutAsync(string bucket, string key, byte[] bytes, string contentType, string cacheControl, CancellationToken ct)
        {
            if (Fail is not null) throw Fail;
            Puts.Add(new Put(bucket, key, bytes, contentType, cacheControl));
            return Task.CompletedTask;
        }
    }
}
