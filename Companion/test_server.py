import asyncio
import json
from pathlib import Path
import tempfile

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def test_snapshot():
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "summary.json"
        rows = [
            {"exercise": f"Lift {i:02d}", "sets": 4, "sessions": 2, "bestKg": 80, "bestReps": 12}
            for i in range(60)
        ]
        rows.append({"exercise": "Squat", "sets": 4, "sessions": 2, "bestKg": 80, "bestReps": 12})
        path.write_text(json.dumps(rows))
        params = StdioServerParameters(command=str(Path(__file__).resolve().parent / "target/release/move-mcp"), args=[str(path)])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            assert len((await client.list_tools()).tools) == 2
            result = await client.call_tool("search_exercises", {"query": "squ"})
            assert not result.isError and "Squat" in result.content[0].text
            page0 = await client.call_tool("search_exercises", {"query": "", "offset": 0})
            page1 = await client.call_tool("search_exercises", {"query": "", "offset": 25})
            page2 = await client.call_tool("search_exercises", {"query": "", "offset": 50})
            assert len(page0.structuredContent["result"]) == 25
            assert len(page1.structuredContent["result"]) == 25
            assert len(page2.structuredContent["result"]) == 11
            assert (await client.call_tool("search_exercises", {"offset": -1})).isError
            totals = await client.call_tool("training_totals", {})
            assert totals.structuredContent == {"exercises": 61, "sets": 244}
        params.args.extend(["--drafts", temp])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            lift = {"name": "Squat", "sets": 3, "reps": 8, "kg": 62.5}
            result = await client.call_tool("propose_routine", {"exercises": [lift]})
            assert not result.isError, result
            drafts = list(Path(temp).glob("*.txt"))
            assert len(drafts) == 1 and drafts[0].read_text() == "Squat 3x8 @ 62.500 kg\n"
            result = await client.call_tool("propose_routine", {"exercises": [dict(lift, maxReps=12)]})
            assert not result.isError, result
            drafts = list(Path(temp).glob("*.txt"))
            assert any(file.read_text() == "Squat 3x8-12 @ 62.500 kg\n" for file in drafts)
            for bad in [[], [dict(lift, maxReps=7)], [dict(lift, name="A\nB")], [dict(lift, kg=-1)], [lift] * 81]:
                assert (await client.call_tool("propose_routine", {"exercises": bad})).isError
            assert list(Path(temp).glob("*.txt")) == drafts


if __name__ == "__main__":
    asyncio.run(test_snapshot())
