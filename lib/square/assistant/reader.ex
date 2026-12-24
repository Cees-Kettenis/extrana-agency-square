defmodule Square.Assistant.Reader do
  @moduledoc "Local, bounded extraction. Only accepts paths created by LiveView uploads."
  import Square.I18n, only: [t_mark: 1, ui_text: 1]
  alias Square.Assistant.Terms
  @invalid t_mark("Could not read that file. Try a text PDF, clear photo or pasted text.")
  @voice_error t_mark(
                 "Could not transcribe this recording. Use clear English speech up to two minutes or type the note."
               )

  @transcribe """
  import io,sys
  import av, numpy as np
  from faster_whisper import WhisperModel
  with open(sys.argv[1], 'rb') as f:
      audio = io.BytesIO(f.read())
  frames = []
  resampler = av.AudioResampler(format='s16', layout='mono', rate=16000)
  with av.open(audio, format=sys.argv[2], options={'protocol_whitelist':'pipe'}) as container:
      samples = 0
      for frame in container.decode(audio=0):
          frame.pts = None
          for block in resampler.resample(frame):
              samples += block.samples
              if samples > 120 * 16000:
                  sys.exit(2)
              frames.append(block.to_ndarray().ravel())
  wav = np.concatenate(frames).astype(np.float32) / 32768
  model = WhisperModel('tiny.en', device='cpu', compute_type='int8', cpu_threads=2, local_files_only=True)
  segments, _ = model.transcribe(wav, language='en', beam_size=2, vad_filter=True)
  print(' '.join(s.text.strip() for s in segments))
  """

  def voice? do
    root = System.get_env("HF_HOME") || Path.join(System.user_home!(), ".cache/huggingface")

    !is_nil(System.find_executable("uv")) and
      Path.wildcard(
        Path.join(root, "hub/models--Systran--faster-whisper-tiny.en/snapshots/*/model.bin")
      ) != []
  end

  def document(path) do
    result =
      case header(path) do
        <<"%PDF-", _::binary>> -> run("pdftotext", ["-layout", "-f", "1", "-l", "5", path, "-"])
        <<0xFF, 0xD8, 0xFF, _::binary>> -> ocr(path)
        <<137, "PNG\r\n", 26, 10, _::binary>> -> ocr(path)
        _ -> File.read(path)
      end

    with {:ok, text} <- result,
         true <- String.valid?(text),
         fields when map_size(fields) > 0 <- Terms.extract(text) do
      {:ok, fields}
    else
      _ -> {:error, ui_text(@invalid)}
    end
  end

  defp ocr(path), do: run("tesseract", [path, "stdout", "-l", "eng", "--psm", "6"])

  def voice(path) do
    format =
      case header(path) do
        <<"RIFF", _::32, "WAVE", _::binary>> -> "wav"
        <<_::32, "ftyp", _::binary>> -> "mov"
        <<"OggS", _::binary>> -> "ogg"
        <<0x1A, 0x45, 0xDF, 0xA3, _::binary>> -> "matroska"
        <<"ID3", _::binary>> -> "mp3"
        <<0xFF, b, _::binary>> when b >= 224 -> "mp3"
        _ -> nil
      end

    with true <- voice?() && not is_nil(format),
         {:ok, text} <-
           run("uv", [
             "--offline",
             "--no-python-downloads",
             "--no-config",
             "run",
             "--no-project",
             "--python",
             "3.12",
             "--with",
             "faster-whisper==1.2.1",
             "python",
             "-I",
             "-c",
             @transcribe,
             path,
             format
           ]),
         trimmed when trimmed != "" <- String.trim(text),
         true <- String.length(trimmed) <= 2000 do
      {:ok, trimmed}
    else
      _ -> {:error, ui_text(@voice_error)}
    end
  end

  defp header(path) do
    case File.open(path, [:binary, :read], &IO.binread(&1, 16)) do
      {:ok, bytes} -> bytes
      _ -> nil
    end
  end

  defp run(tool, args) do
    with timeout when is_binary(timeout) <- System.find_executable("timeout"),
         limit when is_binary(limit) <- System.find_executable("prlimit"),
         exe when is_binary(exe) <- System.find_executable(tool),
         {data, 0} <-
           System.cmd(
             timeout,
             ["-k", "2", "30", limit, "--cpu=25", "--as=3221225472", "--", exe | args],
             env: [
               {"HF_HUB_OFFLINE", "1"},
               {"OPENBLAS_NUM_THREADS", "1"},
               {"OMP_NUM_THREADS", "2"}
             ]
           ) do
      {:ok, data}
    else
      _ -> :error
    end
  rescue
    ErlangError -> :error
  end
end
