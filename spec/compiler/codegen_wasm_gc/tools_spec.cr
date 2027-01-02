# crystal: strict
require "./spec_helper"

describe "WasmGC tool availability" do
  it "runs when the tool is on PATH" do
    wasm_gc_tool_action(true, nil).run?.should be_true
    wasm_gc_tool_action(true, "1").run?.should be_true
  end

  it "fails for a missing tool when the compiler slice requires it" do
    wasm_gc_tool_action(false, "1").fail?.should be_true
  end

  it "marks a missing tool pending when the requirement is unset" do
    wasm_gc_tool_action(false, nil).pending?.should be_true
  end

  it "treats zero as optional" do
    wasm_gc_tool_action(false, "0").pending?.should be_true
  end

  it "treats an empty value as optional" do
    wasm_gc_tool_action(false, "").pending?.should be_true
  end
end
