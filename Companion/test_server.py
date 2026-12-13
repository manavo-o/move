import asyncio
import sys
import tempfile
from pathlib import Path

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def test():
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "summary.json"
        path.write_text('[{"exercise":"Squat","sets":4,"sessions":2,"bestKg":80,"bestReps":12}]')
        params = StdioServerParameters(command=sys.executable, args=[str(Path(__file__).with_name("server.py")), str(path)])
        async with stdio_client(params) as streams, ClientSession(*streams) as client:
            await client.initialize()
            assert len((await client.list_tools()).tools) == 2
            result = await client.call_tool("search_exercises", {"query": "squ"})
            assert not result.isError and "Squat" in result.content[0].text
            totals = await client.call_tool("training_totals", {})
            assert totals.structuredContent == {"exercises": 1, "sets": 4}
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
    asyncio.run(test())
