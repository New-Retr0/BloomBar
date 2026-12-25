enum SparkShader {
    static let source = """
    // A single gold burst near the top edge. Each quad follows a ballistic arc.
    vertex Flake sparkVertex(uint vertexID [[vertex_id]], uint id [[instance_id]],
                             constant float4 &u [[buffer(0)]]) {
        float seed = float(id) + 2.;
        float t = max(0., u.z - .08 * hashSnow(seed + 13.));
        float angle = seed * 2.399963;
        float speed = 38. + 68.*hashSnow(seed);
        float2 direction = float2(cos(angle),sin(angle));
        float2 v = direction * speed * exp(-1.6*t) + float2(0., 51.*t);
        float2 axis = normalize(v + float2(.0001, 0.));
        float2 q = float2(vertexID & 1, vertexID >> 1)*2.-1.;
        float2 offset = direction*speed*((1.-exp(-1.6*t))/1.6) + float2(0., 25.5*t*t);
        float2 center = float2(u.x*.5, 24.) + offset;
        float2 p = (center + axis*q.x*(1.2+.042*length(v)) + float2(-axis.y,axis.x)*q.y*1.3)/u.xy;
        float opacity = smoothstep(0.,.09,t)*(1.-smoothstep(.45,1.35,t))*(.45+.5*hashSnow(seed+33.));
        Flake out;
        out.position = float4(p.x*2.-1., 1.-p.y*2.,0.,1.);
        out.uv = q;
        out.color = float4(mix(float3(.82,.4,.02),float3(1.,.82,.36),u.w),opacity);
        out.crystal = 0.;
        return out;
    }
    """
}
