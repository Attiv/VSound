#if WINDOWS
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;
using Windows.Storage.Streams;

static class AudioCheck
{
    public static async Task Run(string root)
    {
        const int rate = 44100, seconds = 4, bytes = seconds * rate * 4;
        string sample = Path.Combine(root, "音频 #1.wav");
        using (var writer = new BinaryWriter(File.Create(sample)))
        {
            writer.Write("RIFF"u8);
            writer.Write(bytes + 36);
            writer.Write("WAVEfmt "u8);
            writer.Write(16);
            writer.Write((short)1);
            writer.Write((short)2);
            writer.Write(rate);
            writer.Write(rate * 4);
            writer.Write((short)4);
            writer.Write((short)16);
            writer.Write("data"u8);
            writer.Write(bytes);
            writer.Write(new byte[bytes]);
        }

        // Exercise real codecs without requiring speakers on hosted Windows machines.
        var wav = await StorageFile.GetFileFromPathAsync(sample);
        var path = Path.Combine(root, "音频 #2.mp3");
        var transcoder = new MediaTranscoder { AlwaysReencode = true };
        using (var pcm = await wav.OpenReadAsync())
        using (var encoded = new InMemoryRandomAccessStream())
        {
            var encode = await transcoder.PrepareStreamTranscodeAsync(pcm, encoded,
                MediaEncodingProfile.CreateMp3(AudioEncodingQuality.Medium));
            if (!encode.CanTranscode) throw new InvalidOperationException($"MP3 encoder: {encode.FailureReason}");
            await encode.TranscodeAsync();
            encoded.Seek(0);
            using var input = encoded.AsStreamForRead();
            using var file = File.Create(path);
            await input.CopyToAsync(file);
        }
        var mp3 = await StorageFile.GetFileFromPathAsync(path);

        foreach (var file in new[] { wav, mp3 })
        {
            using var source = MediaSource.CreateFromStorageFile(file);
            await source.OpenAsync();
            if (source.Duration is not { } duration || Math.Abs(duration.TotalSeconds - seconds) > 0.2)
                throw new InvalidOperationException($"Unexpected {file.FileType} duration: {source.Duration}");
            using var output = new InMemoryRandomAccessStream();
            using var input = await file.OpenReadAsync();
            var decode = await transcoder.PrepareStreamTranscodeAsync(input, output,
                MediaEncodingProfile.CreateWav(AudioEncodingQuality.Medium));
            if (!decode.CanTranscode) throw new InvalidOperationException($"{file.FileType} decoder: {decode.FailureReason}");
            await decode.TranscodeAsync();
            if (output.Size < bytes * 0.9) throw new InvalidOperationException($"Short PCM result: {output.Size}");
            Console.WriteLine($"PASS: MediaSource opened {file.FileType} ({duration.TotalSeconds:F2}s), decoded {output.Size} bytes to WAV");
        }
    }
}
#endif
