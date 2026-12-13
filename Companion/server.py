import argparse
from pathlib import Path
from typing import Any
from uuid import UUID, uuid4

from mcp.server.fastmcp import FastMCP
from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, model_validator

import live


class Summary(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, allow_inf_nan=False)
    exercise: str
    sets: int
    sessions: int
    bestKg: float
    bestReps: int


class DraftExercise(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True, allow_inf_nan=False, str_strip_whitespace=True)
    name: str = Field(min_length=1, max_length=120, pattern=r"^[^\p{C}\p{Zl}\p{Zp}]+$")
    sets: int = Field(ge=1, le=50)
    reps: int = Field(ge=1, le=9999)
    kg: float = Field(ge=0, le=100000)
    maxReps: int | None = Field(default=None, ge=1, le=9999, description="Inclusive upper bound, reps is the lower bound")

    @model_validator(mode="after")
    def validate_range(self):
        if self.maxReps is not None and self.maxReps < self.reps:
            raise ValueError("maxReps must be at least reps")
        return self

    @property
    def target(self) -> str:
        return f"{self.reps}-{self.maxReps}" if self.maxReps and self.maxReps != self.reps else str(self.reps)


def build_server(snapshot: Path, drafts: Path | None = None) -> FastMCP:
    records = TypeAdapter(list[Summary]).validate_json(snapshot.read_bytes())
    server = FastMCP("Move")

    @server.tool(description="Find exercise summaries by name. Pages contain up to 25 rows. Planks use seconds.")
    def search_exercises(query: str = "", offset: int = 0) -> list[Summary]:
        if offset < 0:
            raise ValueError("Offset must be nonnegative")
        needle = query.strip().casefold()
        matches = [row for row in records if needle in row.exercise.casefold()]
        return matches[offset : offset + 25]

    @server.tool(description="Return total exercise names and completed sets in this snapshot.")
    def training_totals() -> dict[str, int]:
        return {"exercises": len(records), "sets": sum(row.sets for row in records)}

    if drafts is not None:
        if not drafts.is_dir():
            raise ValueError("Choose an existing drafts folder")

        @server.tool(description="Create a new text draft for review in Move. Use kg and seconds for planks.")
        def propose_routine(exercises: list[DraftExercise]) -> str:
            if not 1 <= len(exercises) <= 80:
                raise ValueError("Include 1–80 exercises")
            text = "".join(
                f"{item.name} {item.sets}x{item.target} @ {item.kg:.3f} kg\n"
                for item in exercises
            )
            if len(text.encode()) > 32768:
                raise ValueError("Draft exceeds 32 KiB")
            path = drafts / f"Move Routine {uuid4()}.txt"
            with path.open("x", encoding="utf-8") as output:
                output.write(text)
            return f"Review {path.name} in Today → Import → Choose Routine File."

    return server


def live_server() -> FastMCP:
    server = FastMCP("Move Live")

    @server.tool(description="Search Move’s built-in exercise names and aliases, 25 per page.")
    def search_catalog(query: str = "", offset: int = 0) -> dict[str, Any]:
        return live.call("search_catalog", query=query, offset=offset)

    @server.tool(description="Find completed exercise summaries by name, 25 per page. Weights in kg, plank reps in seconds.")
    def search_exercises(query: str = "", offset: int = 0) -> dict[str, Any]:
        return live.call("search_exercises", query=query, offset=offset)

    @server.tool(description="Count distinct exercises and completed sets in History.")
    def training_totals() -> dict[str, Any]:
        return live.call("training_totals")

    @server.tool(description="List saved routines, 25 per page. Use get_workout for details.")
    def list_routines(offset: int = 0) -> dict[str, Any]:
        return live.call("list_routines", offset=offset)

    @server.tool(description="Search completed workouts by workout or exercise. Pass the last ID for the next 40.")
    def list_workouts(query: str = "", after: UUID | None = None) -> dict[str, Any]:
        return live.call("list_workouts", query=query, after=str(after).upper() if after else None)

    @server.tool(description="Read a saved routine or completed workout. Weight is kg, plank reps are seconds. Optional target contains lower and upper bounds.")
    def get_workout(id: UUID) -> dict[str, Any]:
        return live.call("get_workout", id=str(id))

    @server.tool(description="Save a new uniquely named routine on iPhone. Requires write access. Use kg and seconds for planks.")
    def create_routine(name: str, exercises: list[DraftExercise]) -> dict[str, Any]:
        if not 1 <= len(exercises) <= 80:
            raise ValueError("Include 1–80 exercises")
        return live.call("create_routine", name=name.strip(), exercises=[item.model_dump(exclude_none=True) for item in exercises])

    return server


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("snapshot", type=Path, nargs="?")
    mode.add_argument("--live", action="store_true", help="Serve the paired iPhone over stdio")
    mode.add_argument("--pair", action="store_true", help="Enter a temporary code from Move")
    parser.add_argument("--drafts", type=Path, help="Opt in to creating routine drafts here")
    args = parser.parse_args()
    if args.drafts and not args.snapshot:
        parser.error("--drafts requires a snapshot")
    if args.pair:
        try:
            live.pair()
        except (OSError, ValueError) as error:
            parser.error(str(error))
    elif args.live:
        live_server().run(transport="stdio")
    else:
        build_server(args.snapshot, args.drafts).run(transport="stdio")
