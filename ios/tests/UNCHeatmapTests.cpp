#include "../UNCHeatmap.h"
#include <cassert>
#include <string>

int main() {
    using namespace bo2heat;
    Snapshot current;
    std::string body(rows * columns * 2, '0');
    body.replace(0, 2, "fF");
    const std::string prefix = "T6IX1 heatmap 42 900 1 6\n";
    assert(parse(prefix + body, current));
    assert(current.generation == 42 && current.grid.front() == 255);
    assert(!parse("T6IX1 heatmap 43 900 0 0\n" + body, current));
    assert(!parse("T6IX1 heatmap 41 900 1 6\n" + body, current));
    assert(!parse("T6IX1 heatmap 43 901 1 6\n" + body, current));
    assert(!parse("T6IX1 heatmap 4294967296 900 1 6\n" + body, current));
    assert(!parse(prefix + body + "0", current));
    assert(!parse(prefix + body.substr(1), current));
    assert(!parse(prefix + body.substr(1) + "g", current));
    assert(current.generation == 42 && current.grid.front() == 255);
    auto texture = raster(current.grid);
    int southernRow = int(17.5 * size / rows);
    auto at = [&](int x, int y) { return texture[y * size + x]; };
    assert(at(14, southernRow) > 250 && at(14, southernRow - 5) < at(14, southernRow));
    assert(at(size - 1, southernRow) > 0 && at(14, size - southernRow) == 0);
    assert(parse("T6IX1 heatmap 43 900 1 0\n" + std::string(1296, '0'), current));
    auto empty = raster(current.grid);
    assert(std::all_of(empty.begin(), empty.end(), [](auto p) { return p == 0; }));
}
