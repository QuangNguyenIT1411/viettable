using System.Text.RegularExpressions;
using Amazon.Runtime;
using Amazon.S3;
using Amazon.S3.Model;

namespace SelfRestaurant.Gateway.Api.Infrastructure.Media;

// AWS deployment: dish images go to one S3 bucket shared by every instance and are served
// through a public HTTPS base URL (CloudFront). No access key in configuration: the AWS SDK
// takes credentials from the EC2 instance role (IAM), or from the developer's AWS profile.
public sealed record S3MediaSettings(string Bucket, string Region, Uri PublicBaseUrl, Uri? ServiceUrl = null)
{
    // Optional S3-compatible endpoint (MinIO) for the local multi-instance rehearsal only.
    // Absent on AWS, where the SDK resolves the regional S3 endpoint itself.
    public static bool TryServiceUrl(string? value, out Uri? url)
    {
        url = null;
        if (string.IsNullOrEmpty(value)) return true;
        if (!Uri.TryCreate(value, UriKind.Absolute, out var parsed)
            || (parsed.Scheme != Uri.UriSchemeHttp && parsed.Scheme != Uri.UriSchemeHttps)
            || !string.IsNullOrEmpty(parsed.UserInfo) || parsed.AbsolutePath != "/"
            || !string.IsNullOrEmpty(parsed.Query) || !string.IsNullOrEmpty(parsed.Fragment)) return false;
        url = parsed;
        return true;
    }

    public AmazonS3Config ClientConfig() => ServiceUrl is null
        ? new AmazonS3Config { RegionEndpoint = Amazon.RegionEndpoint.GetBySystemName(Region) }
        : new AmazonS3Config { ServiceURL = ServiceUrl.AbsoluteUri, ForcePathStyle = true, AuthenticationRegion = Region };

    public static S3MediaSettings FromConfiguration(IConfiguration configuration)
    {
        var bucket = configuration["MediaStorage:S3:Bucket"] ?? "";
        // S3 bucket naming rules (no dots: virtual-hosted HTTPS certificates do not cover them).
        if (!Regex.IsMatch(bucket, "^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$"))
            throw new InvalidOperationException("Invalid S3 media bucket.");
        var region = configuration["MediaStorage:S3:Region"] ?? "";
        if (!Regex.IsMatch(region, "^[a-z]{2}(-[a-z]+)+-[0-9]$"))
            throw new InvalidOperationException("Invalid S3 media region.");
        if (!TryPublicBaseUrl(configuration["MediaStorage:S3:PublicBaseUrl"], out var publicBase))
            throw new InvalidOperationException("Invalid S3 media public base URL.");
        if (!TryServiceUrl(configuration["MediaStorage:S3:ServiceUrl"], out var serviceUrl))
            throw new InvalidOperationException("Invalid S3 media service URL.");
        return new S3MediaSettings(bucket, region, publicBase, serviceUrl);
    }

    // https only, host only (no path, port, credentials, query or fragment): the URL is
    // returned to clients and used as a redirect target, so it must not be an open redirect.
    public static bool TryPublicBaseUrl(string? value, out Uri url) =>
        Uri.TryCreate(value, UriKind.Absolute, out url!) && url.Scheme == Uri.UriSchemeHttps && url.IsDefaultPort
        && string.IsNullOrEmpty(url.UserInfo) && string.IsNullOrEmpty(url.Query) && string.IsNullOrEmpty(url.Fragment)
        && url.AbsolutePath == "/";
}

public interface IS3ObjectWriter
{
    Task PutAsync(string bucket, string key, byte[] bytes, string contentType, string cacheControl, CancellationToken ct);
}

public sealed class AwsS3ObjectWriter(IAmazonS3 s3) : IS3ObjectWriter
{
    public async Task PutAsync(string bucket, string key, byte[] bytes, string contentType, string cacheControl, CancellationToken ct)
    {
        using var body = new MemoryStream(bytes, writable: false);
        var request = new PutObjectRequest
        {
            BucketName = bucket, Key = key, InputStream = body, ContentType = contentType, AutoCloseStream = false
        };
        request.Headers.CacheControl = cacheControl;
        await s3.PutObjectAsync(request, ct);
    }
}

public sealed class S3DishMediaStorage(IS3ObjectWriter writer, S3MediaSettings settings) : IDishMediaStorage
{
    public async Task<string> SaveAsync(string fileName, Stream content, string? previousPublicPath, CancellationToken ct)
    {
        var upload = await DishMediaUpload.ReadAsync(fileName, content, ct);
        try
        {
            await writer.PutAsync(settings.Bucket, upload.ObjectKey, upload.Bytes, upload.ContentType,
                "public, max-age=31536000, immutable", ct);
        }
        catch (AmazonS3Exception ex)
        {
            // Status only: AWS error bodies can carry request ids and bucket details.
            throw new InvalidOperationException($"Cloud media upload rejected (HTTP {(int)ex.StatusCode}).");
        }
        catch (AmazonServiceException) { throw new InvalidOperationException("Cloud media upload unavailable."); }
        catch (HttpRequestException) { throw new InvalidOperationException("Cloud media upload unavailable."); }
        return new Uri(settings.PublicBaseUrl, upload.ObjectKey).AbsoluteUri;
    }
}
