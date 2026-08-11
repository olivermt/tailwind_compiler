defmodule TailwindCompilerZig.PackageIdentityTest do
  use ExUnit.Case, async: true

  test "uses a distinct package, OTP application, and public namespace" do
    project = Mix.Project.config()

    assert project[:app] == :tailwind_compiler_zig
    assert project[:version] == "1.0.0"
    assert project[:package][:licenses] == ["MIT"]
    assert Code.ensure_loaded?(TailwindCompilerZig)
    refute Code.ensure_loaded?(TailwindCompiler)
  end

  test "loads the renamed NIF artifact from the renamed OTP application" do
    expected =
      Path.join([
        "tailwind_compiler_zig",
        "priv",
        "native",
        "Elixir.TailwindCompilerZig.NIF"
      ])

    assert String.ends_with?(TailwindCompilerZig.Native.nif_path(), expected)
  end
end
