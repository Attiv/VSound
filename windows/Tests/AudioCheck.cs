#if WINDOWS
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Storage.Streams;

static class AudioCheck
{
    public static async Task Run()
    {
        const int rate = 44100, seconds = 4, bytes = seconds * rate * 4;
        using var sample = new MemoryStream();
        using (var writer = new BinaryWriter(sample))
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

        // Media Foundation can retain file handles until process exit; keep codec fixtures in memory.
        using var wav = new InMemoryRandomAccessStream();
        await wav.WriteAsync(sample.ToArray().AsBuffer());
        wav.Seek(0);
        using var mp3 = new InMemoryRandomAccessStream();
        var transcoder = new MediaTranscoder { AlwaysReencode = true };
        using var pcm = wav.CloneStream();
        var encode = await transcoder.PrepareStreamTranscodeAsync(pcm, mp3,
            MediaEncodingProfile.CreateMp3(AudioEncodingQuality.Medium));
        if (!encode.CanTranscode) throw new InvalidOperationException($"MP3 encoder: {encode.FailureReason}");
        await encode.TranscodeAsync();
        mp3.Seek(0);

        foreach (var (file, type) in new[] { (wav, "audio/wav"), (mp3, "audio/mpeg") })
        {
            using var probe = file.CloneStream();
            using var source = MediaSource.CreateFromStream(probe, type);
            await source.OpenAsync();
            if (source.Duration is not { } duration || Math.Abs(duration.TotalSeconds - seconds) > 0.2)
                throw new InvalidOperationException($"Unexpected {type} duration: {source.Duration}");
            using var output = new InMemoryRandomAccessStream();
            using var input = file.CloneStream();
            var decode = await transcoder.PrepareStreamTranscodeAsync(input, output,
                MediaEncodingProfile.CreateWav(AudioEncodingQuality.Medium));
            if (!decode.CanTranscode) throw new InvalidOperationException($"{type} decoder: {decode.FailureReason}");
            await decode.TranscodeAsync();
            if (output.Size < bytes * 0.9) throw new InvalidOperationException($"Short PCM result: {output.Size}");
            Console.WriteLine($"PASS: MediaSource opened {type} ({duration.TotalSeconds:F2}s), decoded {output.Size} bytes to WAV");
        }
    }
}
#endif
