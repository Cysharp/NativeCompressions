using System.Buffers;

namespace NativeCompressions.Tests;

// Regressions from the review of the update to lz4 v1.12.0. Each test names the review item it covers.
public class ReviewRegressionTest14
{
    static byte[] RandomBytes(int length, int seed)
    {
        var data = new byte[length];
        new Random(seed).NextBytes(data);
        return data;
    }

    // ---- 1. Since v1.12.0 LZ4F_getFrameInfo answers an empty source after a frame ended with the parameters of that frame.
    //         LZ4Decoder.GetFrameInfo kept that answer and gave it again for the header of the next frame.

    [Fact]
    public void LZ4Decoder_GetFrameInfoAfterFrameEnd_IsNotTheNextFrame()
    {
        var data = RandomBytes(1000, 1);
        var first = LZ4.Compress(data, LZ4CompressionOptions.Default with { ContentChecksumFlag = ContentChecksum.ContentChecksumEnabled, ContentSize = (ulong)data.Length });
        var second = LZ4.Compress(data, LZ4CompressionOptions.Default with { BlockChecksumFlag = BlockChecksum.BlockChecksumEnabled });

        using var decoder = new LZ4Decoder();
        var result = new byte[data.Length];
        Assert.Equal(OperationStatus.Done, decoder.Decompress(first, result, out var consumed, out var written));
        Assert.Equal(first.Length, consumed);
        Assert.Equal(data.Length, written);

        if (LZ4.VersionNumber >= 1_12_00)
        {
            // the frame that just ended
            var ended = decoder.GetFrameInfo(default, out var endedConsumed);
            Assert.Equal(0, endedConsumed);
            Assert.Equal(ContentChecksum.ContentChecksumEnabled, ended.ContentChecksumFlag);
            Assert.Equal((ulong)data.Length, ended.ContentSize);
            Assert.Equal(ended, decoder.GetFrameInfo(default, out _));
        }
        else
        {
            Assert.Throws<LZ4Exception>(() => decoder.GetFrameInfo(default, out _));
        }

        // the header of the next frame is read, not answered from the frame before it
        var next = decoder.GetFrameInfo(second, out var headerLength);
        Assert.True(headerLength > 0);
        Assert.Equal(ContentChecksum.NoContentChecksum, next.ContentChecksumFlag);
        Assert.Equal(BlockChecksum.BlockChecksumEnabled, next.BlockChecksumFlag);
        Assert.Equal(0ul, next.ContentSize);

        Array.Clear(result);
        Assert.Equal(OperationStatus.Done, decoder.Decompress(second.AsSpan(headerLength), result, out consumed, out written));
        Assert.Equal(second.Length - headerLength, consumed);
        Assert.Equal(data, result);
    }

    [Fact]
    public void LZ4Decoder_GetFrameInfoAfterReset_HasNoFrameToAnswerFor()
    {
        var data = RandomBytes(1000, 2);
        var frame = LZ4.Compress(data);

        using var decoder = new LZ4Decoder();
        var result = new byte[data.Length];
        Assert.Equal(OperationStatus.Done, decoder.Decompress(frame, result, out _, out _));

        decoder.Reset();
        Assert.Throws<LZ4Exception>(() => decoder.GetFrameInfo(default, out _));

        // the decoder is still usable, a header that cannot be read does not fail it
        Assert.Equal(OperationStatus.Done, decoder.Decompress(frame, result, out _, out var written));
        Assert.Equal(data.Length, written);
        Assert.Equal(data, result);
    }

    // ---- 2. Since v1.12.0 lz4frame refuses a context that failed until it is reset. The decoder answers the same way without
    //         reaching lz4, and a reset makes both usable again.

    [Fact]
    public void LZ4Decoder_AfterInvalidData_ResetStartsOver()
    {
        var data = RandomBytes(1000, 3);
        var frame = LZ4.Compress(data, LZ4CompressionOptions.Default with { ContentChecksumFlag = ContentChecksum.ContentChecksumEnabled });
        var broken = frame.ToArray();
        broken[^1] ^= 255; // the content checksum

        using var decoder = new LZ4Decoder();
        var result = new byte[data.Length];
        Assert.Equal(OperationStatus.InvalidData, decoder.Decompress(broken, result, out var consumed, out var written));
        Assert.Equal(0, consumed);
        Assert.Equal(0, written);
        Assert.Equal(OperationStatus.InvalidData, decoder.Decompress(frame, result, out _, out _));
        Assert.Throws<LZ4Exception>(() => decoder.GetFrameInfo(frame, out _));

        decoder.Reset();
        var info = decoder.GetFrameInfo(frame, out var headerLength);
        Assert.Equal(ContentChecksum.ContentChecksumEnabled, info.ContentChecksumFlag);
        Assert.Equal(OperationStatus.Done, decoder.Decompress(frame.AsSpan(headerLength), result, out _, out written));
        Assert.Equal(data.Length, written);
        Assert.Equal(data, result);
    }
}
