defmodule TailwindCompilerZig.Native do
  @moduledoc false

  @version Mix.Project.config()[:version]
  @github_repo "olivermt/tailwind_compiler_zig"
  @source_build_env "TAILWIND_COMPILER_ZIG_PATH"
  @wasm_path_env "TAILWIND_COMPILER_ZIG_WASM_PATH"

  @doc """
  Determine whether to use a precompiled NIF.

  Returns `true` if a precompiled NIF is available (cached or downloaded).
  Returns `false` if `TAILWIND_COMPILER_ZIG_PATH` is set, or if no precompiled
  NIF could be found and Zigler is available for a source-build fallback.

  When `TAILWIND_COMPILER_ZIG_WASM_PATH` is set, also downloads and installs the WASM
  binary to the specified path during compilation.
  """
  def use_precompiled? do
    if wasm_path = System.get_env(@wasm_path_env) do
      install_wasm!(wasm_path)
    end

    cond do
      force_build?() ->
        ensure_zigler!()
        false

      ensure_precompiled() ->
        true

      Code.ensure_loaded?(Zig) ->
        log("Falling back to compiling from source with Zigler...")
        false

      true ->
        Mix.raise("""
        No precompiled TailwindCompilerZig NIF is available for #{target()}.
        To build from source, add {:zigler, "~> 0.16.0", runtime: false} to your
        dependencies and compile with #{@source_build_env}=true.
        """)
    end
  end

  @doc """
  Whether to force building from source via Zigler.
  """
  def force_build? do
    System.get_env(@source_build_env) != nil
  end

  @doc """
  Returns the NIF path (without extension) for `:erlang.load_nif/2`.
  Uses `:code.priv_dir/1` so it works at runtime (including in releases).
  """
  def nif_path do
    priv =
      case :code.priv_dir(:tailwind_compiler_zig) do
        {:error, _} -> build_priv_dir()
        path -> List.to_string(path)
      end

    Path.join([priv, "native", "Elixir.TailwindCompilerZig.NIF"])
  end

  @doc """
  The target triple for the current platform (e.g. "aarch64-macos").
  """
  def target do
    "#{arch()}-#{os()}"
  end

  # --- Private ---

  defp ensure_precompiled do
    so_path = nif_so_path()

    if File.exists?(so_path) do
      true
    else
      download_nif()
    end
  end

  defp install_wasm!(wasm_path) do
    dest =
      if Path.extname(wasm_path) == ".wasm" do
        wasm_path
      else
        Path.join(wasm_path, "tailwind_compiler_zig.wasm")
      end

    dir = Path.dirname(dest)

    unless File.dir?(dir) do
      Mix.raise("#{@wasm_path_env} directory does not exist: #{dir}")
    end

    # Download to a temp location, then copy to the target
    tmp_dir =
      Path.join(
        System.tmp_dir!(),
        "tailwind_compiler_zig_wasm_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp_dir)

    case download_and_extract(wasm_download_url(), tmp_dir) do
      :ok ->
        tmp_file = Path.join(tmp_dir, "tailwind_compiler_zig.wasm")

        if File.exists?(tmp_file) do
          File.cp!(tmp_file, dest)
          File.rm_rf!(tmp_dir)
          log("Installed WASM binary to #{dest}")
        else
          File.rm_rf!(tmp_dir)
          Mix.raise("WASM archive did not contain tailwind_compiler_zig.wasm")
        end

      {:error, reason} ->
        File.rm_rf!(tmp_dir)
        Mix.raise("Could not download WASM binary: #{inspect(reason)}")
    end
  end

  defp nif_so_path do
    Path.join(native_dir(), "Elixir.TailwindCompilerZig.NIF#{nif_ext()}")
  end

  defp nif_ext do
    case :os.type() do
      {:win32, _} -> ".dll"
      _ -> ".so"
    end
  end

  defp native_dir do
    Path.join(build_priv_dir(), "native")
  end

  defp build_priv_dir do
    Path.join([Mix.Project.build_path(), "lib", "tailwind_compiler_zig", "priv"])
  end

  defp download_nif do
    target_triple = target()

    if String.contains?(target_triple, "unknown") do
      log("Unsupported platform: #{target_triple}, skipping precompiled NIF download")
      false
    else
      url = nif_download_url(target_triple)
      log("Downloading precompiled NIF for #{target_triple}...")

      dest = native_dir()
      File.mkdir_p!(dest)

      case download_and_extract(url, dest) do
        :ok ->
          if File.exists?(nif_so_path()) do
            log("Successfully installed precompiled NIF")
            true
          else
            log("Archive did not contain expected NIF file")
            false
          end

        {:error, reason} ->
          log("Could not download precompiled NIF: #{inspect(reason)}")
          log("Precompiled NIF is unavailable")
          false
      end
    end
  end

  defp nif_download_url(target_triple) do
    "https://github.com/#{@github_repo}/releases/download/v#{@version}/tailwind_compiler_zig-nif-#{target_triple}.tar.gz"
  end

  defp wasm_download_url do
    "https://github.com/#{@github_repo}/releases/download/v#{@version}/tailwind_compiler_zig-wasm.tar.gz"
  end

  defp ensure_zigler! do
    unless Code.ensure_loaded?(Zig) do
      Mix.raise("""
      #{@source_build_env} requests a source build, but Zigler is not available.
      Add {:zigler, "~> 0.16.0", runtime: false} to your dependencies first.
      """)
    end
  end

  defp download_and_extract(url, dest) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    url = String.to_charlist(url)

    http_options = [ssl: ssl_opts()]
    options = [body_format: :binary]

    case :httpc.request(:get, {url, []}, http_options, options) do
      {:ok, {{_, 200, _}, _headers, body}} ->
        :erl_tar.extract({:binary, body}, [:compressed, {:cwd, String.to_charlist(dest)}])

      {:ok, {{_, status, _}, _headers, _body}} ->
        {:error, "HTTP #{status}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp ssl_opts do
    cacerts =
      if System.otp_release() >= "25" do
        try do
          :public_key.cacerts_get()
        rescue
          _ -> nil
        end
      end

    if cacerts do
      [
        verify: :verify_peer,
        cacerts: cacerts,
        depth: 2,
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    else
      [verify: :verify_none]
    end
  end

  defp arch do
    arch_str = :erlang.system_info(:system_architecture) |> List.to_string()

    cond do
      String.starts_with?(arch_str, "aarch64") -> "aarch64"
      String.starts_with?(arch_str, "arm") -> "aarch64"
      String.contains?(arch_str, "x86_64") -> "x86_64"
      String.contains?(arch_str, "amd64") -> "x86_64"
      true -> "unknown"
    end
  end

  defp os do
    case :os.type() do
      {:unix, :linux} -> "linux"
      {:unix, :darwin} -> "macos"
      {:win32, _} -> "windows"
      _ -> "unknown"
    end
  end

  defp log(message) do
    if function_exported?(Mix, :shell, 0) do
      Mix.shell().info(message)
    end
  end
end
