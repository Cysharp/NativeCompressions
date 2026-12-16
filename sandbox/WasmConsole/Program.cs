using BlazorWasm;

var lines = await WasmSmoke.RunAsync();
foreach (var line in lines)
{
    Console.WriteLine(line);
}

// main.mjs exits Node.js with this code, so a failed round trip fails the CI step.
return lines.Any(x => x.StartsWith("FAIL")) ? 1 : 0;
