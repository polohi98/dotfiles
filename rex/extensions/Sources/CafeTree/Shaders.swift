/// Ported to Metal from https://github.com/polo871209/opengarden/blob/main/packages/core/src/wgsl.ts
let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Look {
      float4 crown[4], moss[4], bark, barkShade, sun;
      float crownShape, crownDabShare, mossShape, mossDabShare;
      float4 snow;
    };
    struct Frame {
      Look looks[2];
      float4x4 eye;
      float4x4 sun;
      float4 right, up, sunRight, sunUp;
      float2 size, wipeOrigin;
      float time, grow, blow, treeHeight, wipe;
      uint crownLeaves;
    };
    struct Leaf { float4 positionSize, normalAngle; float number, arrival, exposure, isMoss; };
    struct Fall { float4 startSpawn, velocityAirTime, terminalRestTime; float seed, size, spin, number; };
    struct Bark { float4 positionArrival, normal, center, uv; };

    constant float3 SUN = float3(0.8349, 0.3256, 0.4439);
    constant float3 WIND = float3(-0.9404, 0.0, -0.3401);
    constant float3 ACROSS = float3(0.3401, 0.0, -0.9404);
    constant float TAU = 6.2831853;
    constant float UNITS_PER_LEAF = 128.0;
    constant float2 POISSON[16] = {
      float2(-0.942, -0.399), float2(0.946, -0.769), float2(-0.094, -0.929), float2(0.345, 0.294),
      float2(-0.916, 0.458), float2(-0.815, -0.879), float2(-0.383, 0.277), float2(0.975, 0.756),
      float2(0.443, -0.975), float2(0.537, -0.474), float2(-0.265, -0.419), float2(0.792, 0.191),
      float2(-0.242, 0.997), float2(-0.814, 0.914), float2(0.200, 0.786), float2(0.144, -0.141),
    };

    float hash11(float n) { return fract(sin(n) * 43758.5453); }
    float hash12(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

    float moundHeight(float2 xz) {
      return 0.32 * pow(max(0.0, 1.0 - dot(xz, xz) / 3.24), 1.3);
    }

    float easeOutBack(float x) {
      float y = x - 1.0;
      return 1.0 + 2.9 * y * y * y + 1.9 * y * y;
    }

    float grown(constant Frame& frame, float arrival) {
      return saturate((frame.grow * 1.12 - arrival) / 0.12);
    }

    float3 sway(float3 p, constant Frame& frame) {
      float h = max(p.y - 0.25, 0.0) / frame.treeHeight;
      float bend = 0.5 * h * h;
      float t = frame.time;
      float swing = 0.55 + 0.45 * sin(t * 0.9 + p.x * 0.22 + p.z * 0.17);
      float gust = 0.5 + 0.5 * sin(t * 0.31 + 1.7) * sin(t * 0.53 + 0.4);
      float3 offset = WIND * bend * (0.18 + 0.32 * swing * (0.6 + 0.8 * gust));
      offset += ACROSS * bend * 0.08 * sin(t * 1.7 + p.y * 0.9 + p.x);
      offset.y -= bend * 0.05 * (0.5 + 0.5 * sin(t * 1.1 + p.z));
      return p + offset;
    }

    float sunlight(depth2d<float> map, float4 coord, float bias) {
      constexpr sampler compare(filter::linear, compare_func::less_equal, address::clamp_to_edge);
      float2 uv = coord.xy * float2(0.5, -0.5) + 0.5;
      float lit = 0.0;
      for (float2 offset : POISSON) {
        lit += map.sample_compare(compare, uv + offset * 0.0012, coord.z - bias);
      }
      return lit / 16.0;
    }

    struct Season { uint look; float rim; };

    Season seasonAt(float2 pixel, constant Frame& frame) {
      if (frame.wipe <= 0.0) return { 0, 0.0 };
      float aspect = frame.size.x / frame.size.y;
      float2 q = (float2(pixel.x, frame.size.y - pixel.y) / frame.size - frame.wipeOrigin) * float2(aspect, 1.0);
      float theta = atan2(q.y, q.x);
      float phase = frame.wipe * 4.0;
      float wobble = 1.0 + 0.045 * sin(theta * 5.0 + phase) + 0.025 * sin(theta * 9.0 - phase * 1.7 + 1.1)
        + 0.012 * sin(theta * 17.0 + phase * 2.3);
      float front = frame.wipe * (length(float2(aspect, 1.0)) * 1.15 + 0.024) - length(q) * wobble;
      return { front > 0.0 ? 1u : 0u, 1.0 - smoothstep(0.004, 0.012, abs(front - 0.006)) };
    }

    float3 rampColor(constant float4* ramp, float k) {
      if (k < 0.38) return mix(ramp[0].xyz, ramp[1].xyz, smoothstep(0.0, 0.38, k));
      if (k < 0.74) return mix(ramp[1].xyz, ramp[2].xyz, smoothstep(0.38, 0.74, k));
      return mix(ramp[2].xyz, ramp[3].xyz, smoothstep(0.74, 1.0, k));
    }

    float2 quadCorner(uint vertexId) {
      return float2(vertexId & 1, vertexId >> 1) - 0.5;
    }

    float2 turned(float2 p, float angle) {
      float c = cos(angle), s = sin(angle);
      return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    enum Shape : uint { BLOSSOM = 0, DAB = 1, LEAF = 2 };

    float insideDistance(float2 p, uint shape) {
      p *= UNITS_PER_LEAF;
      if (shape == LEAF) return 25.0 * (1.0 - (p.y + 2.0) * (p.y + 2.0) / 3136.0) - abs(p.x);
      float angle = atan2(p.y, p.x);
      if (shape == DAB) {
        return (1.0 + 0.07 * sin(2.0 * angle + 1.3)) / length(float2(cos(angle) / 54.0, sin(angle) / 29.0)) - length(p);
      }
      float petal = abs(fract(angle / TAU * 5.0) - 0.5) * TAU / 5.0;
      return (petal < 0.15 ? 44.0 + 57.0 * petal : 52.6 - 60.0 * (petal - 0.15) * (petal - 0.15)) - length(p);
    }

    float shapeTone(float2 p, uint shape) {
      p *= UNITS_PER_LEAF;
      if (shape == BLOSSOM) return 0.06 - 0.13 * saturate(1.0 - length(p) / 20.0);
      if (shape == DAB) return 0.06;
      float side = abs(p.x);
      float vein = abs(fract((p.y + side * 0.667) / 12.0 + 0.5) - 0.5) * 12.0;
      float line = min(side, side < 18.0 ? vein : 9.0);
      return 0.06 - 0.09 * (1.0 - smoothstep(0.6, 1.8, line));
    }

    enum Kind : uint { CROWN = 0, MOSS = 1, FALLEN = 2, PETAL = 3, SNOWFLAKE = 4 };

    uint shapeOf(uint kind, float rnd, constant Look& look) {
      if (kind == PETAL) return uint(look.crownShape);
      if (kind == SNOWFLAKE) return DAB;
      float2 shape = kind == MOSS
        ? float2(look.mossShape, look.mossDabShare)
        : float2(look.crownShape, look.crownDabShare);
      return fract(rnd * 7.31) < shape.y ? DAB : uint(shape.x);
    }

    struct LeafOut {
      float4 position [[position]];
      float2 uv;
      float3 normal;
      float4 shadow;
      float rnd, exposure, flip, landed;
      uint kind [[flat]];
    };

    LeafOut placeLeaf(Leaf leaf, float fellAt, uint vertexId, constant Frame& frame,
                       float4x4 view, float3 right, float3 up) {
      bool moss = leaf.isMoss > 0.5;
      float rnd = leaf.number;
      float t = frame.time;
      float size = leaf.positionSize.w;
      float angle = leaf.normalAngle.w;
      float3 p = leaf.positionSize.xyz;
      if (!moss) {
        float share = frame.blow > 0.0 ? 1.0 : grown(frame, leaf.arrival);
        size *= share > 0.0 ? easeOutBack(share) : 0.0;
        float lead = saturate(0.5 - dot(p, WIND) * 0.12);
        p = sway(p, frame) + WIND * sin(t * (3.1 + rnd * 1.7) + rnd * 17.0) * 0.0125;
        angle += sin(t * (2.6 + rnd * 2.2) + rnd * 40.0) * 0.11;

        float blow = saturate((frame.blow - rnd * 0.32 - lead * 0.22) / 0.46);
        float3 scatter = float3(hash11(rnd * 91.0) - 0.5, hash11(rnd * 37.0) - 0.35, hash11(rnd * 53.0) - 0.5);
        p += WIND * (7.0 + rnd * 7.0) * blow * blow + scatter * 5.0 * blow;
        p += (float3(0.0, sin(blow * 3.0 + rnd * 9.0) * 0.6, 0.0) + ACROSS * sin(blow * 5.0 + rnd * 20.0) * 0.8) * blow;
        angle += blow * (5.0 + rnd * 9.0);
        size *= 1.0 - smoothstep(0.6, 1.0, blow);

        float regrown = saturate((t - fellAt - 18.0) / 0.5);
        size *= regrown > 0.0 ? easeOutBack(regrown) : 0.0;
      }
      float2 corner = quadCorner(vertexId);
      float2 q = turned(corner, angle) * size;
      float3 world = p + right * q.x + up * q.y;
      LeafOut out;
      out.position = view * float4(world, 1.0);
      out.shadow = frame.sun * float4(world, 1.0);
      out.uv = corner;
      out.normal = leaf.normalAngle.xyz;
      out.rnd = rnd;
      out.exposure = leaf.exposure;
      out.flip = 1.0;
      out.landed = 0.0;
      out.kind = moss ? MOSS : CROWN;
      return out;
    }

    vertex LeafOut leafVertex(uint vertexId [[vertex_id]], uint index [[instance_id]],
                              constant Frame& frame [[buffer(0)]], const device Leaf* leaves [[buffer(1)]],
                              const device float* fellAt [[buffer(2)]]) {
      return placeLeaf(leaves[index], fellAt[index], vertexId, frame, frame.eye, frame.right.xyz, frame.up.xyz);
    }

    vertex LeafOut leafShadowVertex(uint vertexId [[vertex_id]], uint index [[instance_id]],
                                    constant Frame& frame [[buffer(0)]], const device Leaf* leaves [[buffer(1)]],
                                    const device float* fellAt [[buffer(2)]]) {
      return placeLeaf(leaves[index], fellAt[index], vertexId, frame, frame.sun, frame.sunRight.xyz, frame.sunUp.xyz);
    }

    struct Path { float3 start, velocity, terminal; float age, airTime, life, seed, size, spin, rnd; uint kind; };

    LeafOut placeFalling(Path path, uint vertexId, constant Frame& frame) {
      float air = clamp(path.age, 0.0, path.airTime);
      float eased = (1.0 - exp(-2.4 * air)) / 2.4;
      float3 p = path.start + path.velocity * eased + path.terminal * (air - eased);
      float3 across = normalize(float3(-path.terminal.z, 0.0, path.terminal.x));
      float flutter = smoothstep(0.0, 0.8, air) * (1.0 - smoothstep(path.airTime - 0.6, path.airTime, air));
      p += across * sin(air * (1.8 + fract(path.seed * 5.1)) + path.seed * 30.0)
        * (path.kind == SNOWFLAKE ? 0.12 : 0.3) * flutter;
      float landed = smoothstep(path.airTime, path.airTime + 0.18, path.age);
      float lift = length(p.xz) < 1.8 ? 0.07 : 0.012;
      p.y = max(p.y, moundHeight(p.xz) + landed * (lift + fract(path.seed * 91.0) * 0.008));

      bool knocked = path.kind == FALLEN;
      float flip = abs(cos(air * (2.0 + path.spin)));
      float angle = path.spin * air + path.seed * TAU;
      float2 corner = quadCorner(vertexId);
      float2 q = corner * float2(mix(flip * 0.85 + 0.15, 1.0, landed), 1.0);
      float size = path.size * step(0.0, path.age)
        * (1.0 - smoothstep(path.life - (knocked ? 2.5 : 1.2), path.life, path.age));
      if (!knocked) size *= smoothstep(0.0, 0.3, path.age);
      float2 flat = turned(q, angle) * float2(1.0, mix(1.0, 0.42, landed)) * size;

      LeafOut out;
      float3 world = p + frame.right.xyz * flat.x + frame.up.xyz * flat.y;
      out.position = frame.eye * float4(world, 1.0);
      out.shadow = frame.sun * float4(world, 1.0);
      out.uv = corner;
      out.normal = float3(0.0, 1.0, 0.0);
      out.rnd = path.rnd;
      out.exposure = 1.0;
      out.flip = flip;
      out.landed = landed;
      out.kind = path.kind;
      return out;
    }

    vertex LeafOut fallVertex(uint vertexId [[vertex_id]], uint index [[instance_id]],
                              constant Frame& frame [[buffer(0)]], const device Fall* falls [[buffer(1)]]) {
      Fall fall = falls[index];
      Path path;
      path.start = fall.startSpawn.xyz;
      path.velocity = fall.velocityAirTime.xyz;
      path.terminal = fall.terminalRestTime.xyz;
      path.age = frame.time - fall.startSpawn.w;
      path.airTime = fall.velocityAirTime.w;
      path.life = path.airTime + fall.terminalRestTime.w;
      path.seed = fall.seed;
      path.size = fall.size;
      path.spin = fall.spin;
      path.rnd = fall.number;
      path.kind = FALLEN;
      return placeFalling(path, vertexId, frame);
    }

    vertex LeafOut ambientVertex(uint vertexId [[vertex_id]], uint index [[instance_id]],
                                 constant Frame& frame [[buffer(0)]], const device Leaf* leaves [[buffer(1)]]) {
      float slot = float(index);
      bool snow = index >= \(TreeRenderer.petalCount);
      Path path;
      path.life = 7.0 + 6.0 * hash11(slot + 0.5);
      float clock = frame.time / path.life + hash11(slot + 11.5);
      float seed = slot + 0.37 * fmod(floor(clock), 997.0);
      path.age = fract(clock) * path.life;
      path.seed = hash11(seed + 8.8);
      path.start = snow
        ? float3((hash11(seed + 1.1) - 0.3) * 14.0, 6.0 + 3.0 * hash11(seed + 9.9), (hash11(seed + 4.4) - 0.5) * 10.0)
        : leaves[uint(hash11(seed + 1.1) * float(frame.crownLeaves - 1))].positionSize.xyz;
      path.velocity = float3(0.0);
      float speed = (snow ? 0.35 : 0.55) * (0.7 + 0.6 * hash11(seed + 3.3));
      path.terminal = WIND * 0.9 * (0.55 + 0.6 * hash11(seed + 2.2)) - float3(0.0, speed, 0.0);
      float ground = 0.0;
      for (int i = 0; i < 4; i++) {
        path.airTime = (path.start.y - ground - 0.02) / speed + 0.4166;
        ground = moundHeight(path.start.xz + path.terminal.xz * (path.airTime - 0.4166));
      }
      path.size = 0.16 * (0.85 + 0.5 * hash11(seed + 6.6)) * (snow ? 0.55 : 1.0) * saturate((frame.grow - 0.7) / 0.3);
      path.spin = 1.2 + 2.8 * hash11(seed + 5.5);
      path.rnd = hash11(seed + 7.7);
      path.kind = snow ? SNOWFLAKE : PETAL;
      return placeFalling(path, vertexId, frame);
    }

    fragment float4 leafFragment(LeafOut in [[stage_in]], constant Frame& frame [[buffer(0)]],
                                 depth2d<float> shadowMap [[texture(0)]]) {
      Season season = seasonAt(in.position.xy, frame);
      constant Look& look = frame.looks[season.look];
      if (in.kind == (look.snow.x > 0.5 ? PETAL : SNOWFLAKE)) discard_fragment();
      uint shape = shapeOf(in.kind, in.rnd, look);
      float edge = insideDistance(in.uv, shape);
      float alpha = saturate(edge / max(length(float2(dfdx(edge), dfdy(edge))), 1e-5) + 0.5);
      if (alpha < 0.02) discard_fragment();
      float tone = shapeTone(in.uv, shape);
      float3 color;
      if (in.kind == PETAL || in.kind == SNOWFLAKE) {
        float3 base = look.crown[in.rnd < 0.34 ? 0 : in.rnd < 0.62 ? 1 : in.rnd < 0.84 ? 2 : 3].xyz;
        color = base * mix(0.82 + 0.18 * in.flip, 0.9, in.landed) * (0.97 + tone * 0.5);
      } else if (in.kind == FALLEN) {
        float sun = sunlight(shadowMap, in.shadow, 0.0025);
        float k = 0.5 + (in.rnd - 0.5) * 0.7 + tone + (in.flip - 0.5) * 0.25 * (1.0 - in.landed);
        color = rampColor(look.crown, saturate(k) * mix(0.55, 1.0, sun * mix(1.0, 0.9, in.landed)));
      } else {
        float3 n = normalize(in.normal);
        float light = 0.06 + 0.94 * smoothstep(-0.35, 0.7, dot(n, SUN));
        light *= mix(0.5, 1.0, sunlight(shadowMap, in.shadow, 0.0025));
        light *= mix(0.45, 1.0, smoothstep(0.2, 0.98, in.exposure));
        light += max(n.y, 0.0) * 0.12;
        float k = saturate(light + (in.rnd - 0.5) * (in.kind == MOSS ? 0.3 : 0.22) + tone);
        color = rampColor(in.kind == MOSS ? look.moss : look.crown, k) * mix(float3(1.0), look.sun.xyz, 0.15 * k);
      }
      return float4(mix(color, float3(1.0), season.rim), alpha);
    }

    fragment void leafShadowFragment(LeafOut in [[stage_in]], constant Frame& frame [[buffer(0)]]) {
      if (insideDistance(in.uv, shapeOf(in.kind, in.rnd, frame.looks[0])) < 0.0) discard_fragment();
    }

    struct SolidOut {
      float4 position [[position]];
      float3 normal;
      float3 world;
      float4 shadow;
      float2 uv;
    };

    SolidOut placeBark(Bark bark, constant Frame& frame, float4x4 view) {
      float share = sqrt(grown(frame, bark.positionArrival.w)) * (0.45 + 0.55 * frame.grow);
      float3 center = bark.center.xyz;
      float3 p = sway(center, frame) + (bark.positionArrival.xyz - center) * share;
      SolidOut out;
      out.position = view * float4(p, 1.0);
      out.normal = bark.normal.xyz;
      out.world = p;
      out.shadow = frame.sun * float4(p + bark.normal.xyz * 0.03, 1.0);
      out.uv = bark.uv.xy;
      return out;
    }

    vertex SolidOut barkVertex(uint vertexId [[vertex_id]], constant Frame& frame [[buffer(0)]],
                               const device Bark* bark [[buffer(1)]]) {
      return placeBark(bark[vertexId], frame, frame.eye);
    }

    vertex SolidOut barkShadowVertex(uint vertexId [[vertex_id]], constant Frame& frame [[buffer(0)]],
                                     const device Bark* bark [[buffer(1)]]) {
      return placeBark(bark[vertexId], frame, frame.sun);
    }

    fragment float4 barkFragment(SolidOut in [[stage_in]], constant Frame& frame [[buffer(0)]],
                                 depth2d<float> shadowMap [[texture(0)]]) {
      Season season = seasonAt(in.position.xy, frame);
      constant Look& look = frame.looks[season.look];
      float sun = sunlight(shadowMap, in.shadow, 0.0025);
      float light = smoothstep(-0.5, 0.45, dot(normalize(in.normal), SUN)) * mix(0.35, 1.0, sun);
      float3 color = mix(look.barkShade.xyz, look.bark.xyz, smoothstep(0.25, 0.7, light));
      float ring = fract(in.uv.y * 9.0 + hash12(floor(in.uv * 9.0)) * 0.6);
      color *= 1.0 - 0.1 * smoothstep(0.86, 0.9, ring) * (1.0 - smoothstep(0.95, 0.99, ring));
      color *= 0.95 + hash12(floor(in.uv * float2(14.0, 3.0))) * 0.07;
      float snow = look.snow.x * smoothstep(0.25, 0.6, normalize(in.normal).y);
      color = mix(color, float3(0.957, 0.976, 0.988) * mix(0.82, 1.0, sun), snow);
      return float4(mix(color, float3(1.0), season.rim), 1.0);
    }

    vertex SolidOut moundVertex(uint vertexId [[vertex_id]], constant Frame& frame [[buffer(0)]]) {
      constexpr uint2 corners[6] = { uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(0, 1), uint2(1, 0), uint2(1, 1) };
      uint cell = vertexId / 6;
      float2 at = float2(uint2(cell % 24, cell / 24) + corners[vertexId % 6]);
      float2 xz = float2(cos(at.y * TAU / 72.0), sin(at.y * TAU / 72.0)) * at.x / 24.0 * 1.76;
      float3 p = float3(xz.x, moundHeight(xz), xz.y);
      SolidOut out;
      out.position = frame.eye * float4(p, 1.0);
      out.normal = normalize(float3(xz.x / 1.385, 1.0, xz.y / 1.385));
      out.world = p;
      out.shadow = frame.sun * float4(p + out.normal * 0.05, 1.0);
      out.uv = xz;
      return out;
    }

    fragment float4 moundFragment(SolidOut in [[stage_in]], constant Frame& frame [[buffer(0)]],
                                  depth2d<float> shadowMap [[texture(0)]]) {
      Season season = seasonAt(in.position.xy, frame);
      constant Look& look = frame.looks[season.look];
      float sun = sunlight(shadowMap, in.shadow, 0.0025);
      float light = smoothstep(-0.2, 0.55, dot(normalize(in.normal), SUN)) * mix(0.3, 1.0, sun);
      float3 color = mix(look.moss[0].xyz, look.moss[1].xyz, smoothstep(0.15, 0.75, light));
      return float4(mix(color, float3(1.0), season.rim), 1.0);
    }
    """
