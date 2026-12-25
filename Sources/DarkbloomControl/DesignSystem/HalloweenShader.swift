/// Corner ornaments share the snow renderer’s premultiplied alpha pipeline.
enum HalloweenShader {
    static let source = """

    struct October {
        float4 position [[position]];
        float2 p;
        float motion;
        float dark;
        uint kind [[flat]];
    };

    vertex October halloweenVertex(uint vertexID [[vertex_id]], uint id [[instance_id]],
                                    constant float4 &u [[buffer(0)]]) {
        float2 size = max(u.xy, float2(1.));
        bool compact = size.x < 500.;
        // Two quads in the popover, six in the window, in painter's order.
        uint kind = compact && id == 1 ? 2 : id;
        float2 uv = float2(vertexID & 1, vertexID >> 1);
        float2 p, pos;
        float motion = 0.;
        if (kind == 0) {
            p = uv * float2(91., 103.);
            pos = p * (compact ? .62 : 1.);
            motion = 80. + 3.5*sin(u.z*1.17) + 1.2*sin(u.z*.73);
        } else if (kind == 1) {
            p = uv * float2(165., 55.);
            pos = float2(p.x, size.y - p.y);
        } else if (kind >= 4) {
            // Stagger the spirits so only one rises above the stones at a time.
            bool small = kind == 5;
            float phase = fract(u.z/8. + (small ? .5 : 0.));
            motion = min(phase*2.3, 1.);
            float swing = sin(7.*motion + (small ? 1.8 : 0.));
            float2 center = small ? float2(114.,26.) : float2(80.,44.);
            center += float2(6.*swing + 6.*motion, 49.*motion);
            p = (uv-.5)*float2(24.,28.);
            pos = float2(center.x, size.y-center.y) + float2(-p.x,p.y)*(small ? .73 : .92);
        } else {
            p = (uv - .5) * float2(58., 52.);
            float scale = compact ? .59 : (kind == 2 ? 1. : .64);
            float2 center = compact ? float2(19., 12.) :
                (kind == 2 ? float2(34., 20.) : float2(64., 12.));
            pos = float2(center.x, size.y - center.y) - p*scale;
            float t = u.z + float(kind)*3.7;
            motion = .83 + .09*sin(4.1*t) + .05*sin(7.7*t) + .03*sin(11.9*t);
        }
        // Keep the graveyard in the sidebar gap above the provider status.
        if (!compact && kind > 0) {
            float scale = clamp((size.y-415.)/155., .58, 1.);
            pos = float2(size.x - pos.x*scale, size.y-68.-(size.y-pos.y)*scale);
        }
        October out;
        out.position = float4(1. - 2.*pos/size, 0., 1.);
        out.p = p;
        out.motion = motion;
        out.dark = u.w;
        out.kind = kind;
        return out;
    }

    float octoberLine(float2 p, float2 a, float2 b) {
        float2 d = b-a;
        return length(p-a-d*saturate(dot(p-a,d)/dot(d,d)));
    }

    float4 octoberWeb(float2 p, float y, float dark) {
        // Fold six wedges to form scalloped silk between neighboring spokes.
        float angle = abs(fract(atan2(p.y,p.x)*3.8197186) - .5)*2.;
        float r = length(p);
        float spoke = (1.-angle)*r*.1309;
        float band = abs(fract(r*(1.08-.08*angle*angle)/15. + .5)-.5)*15.;
        float silk = (1.-smoothstep(.04,.66,min(spoke,band))) *
                     smoothstep(2.,10.,r) * (1.-smoothstep(48.,88.,r));
        float silkLine = octoberLine(p,float2(18.,31.),float2(18.,y));
        silk = max(silk,1.-smoothstep(.06,.62,silkLine));
        float2 q = float2(abs(p.x-18.),p.y-y);
        float spider = min(length(q)-3.8,length(q-float2(0.,4.))-2.2);
        if (q.x < 11. && abs(q.y) < 12.) {
            for (int i = 0; i < 4; ++i) {
                float h = float(i)-1.5;
                float2 knee = float2(7.-abs(h),h*4.-1.6);
                float2 foot = float2(10.-abs(h)*2.,h*5.5+1.);
                spider = min(spider,min(octoberLine(q,float2(2.,h),knee),
                                        octoberLine(q,knee,foot))-.39);
            }
        }
        float alpha = max(.26*silk,.49*(1.-smoothstep(-.42,.42,spider)));
        float3 tint = mix(float3(.14,.09,.22),float3(.83,.79,.96),dark);
        return float4(tint*alpha,alpha);
    }

    float octoberStone(float2 p, float lean, float width, float height) {
        float2 q = float2(p.x + lean*p.y, p.y - lean*p.x);
        float arch = length(float2(q.x,max(0.,q.y-height))) - width;
        q.y -= height - 4.;
        float crossCut = min(max(abs(q.x)-.85,abs(q.y)-5.),
                             max(abs(q.x)-3.5,abs(q.y-1.)-.8));
        return max(arch,-crossCut);
    }

    float4 octoberHill(float2 p, float dark) {
        float far = min(octoberStone(p-float2(20.,0.),-.16,8.,31.),
                        octoberStone(p-float2(117.,0.),.13,7.,20.));
        float near = octoberStone(p-float2(73.,0.),-.19,11.,35.);
        float ground = 6. + 3.*sin(.058*p.x) + 2.*sin(.123*p.x);
        float h = p.y-ground;
        float blade = fract((p.x + .04*h*h)/4.9)-.5;
        float grass = max(abs(blade)*4.9 - max(0.,.83-.085*h), h-6.-3.*sin(p.x*.7));
        float front = min(near,min(h,grass));
        float alpha = max(.18*(1.-smoothstep(-.45,.45,far)),
                          .33*(1.-smoothstep(-.45,.45,front)));
        alpha *= 1.-smoothstep(125.,165.,p.x);
        return float4(mix(float3(.15,.09,.23),float3(.004,.002,.013),dark)*alpha,alpha);
    }

    float4 octoberLantern(float2 p, float flame, float dark) {
        float stem = octoberLine(p,float2(0.,12.),float2(2.7,20.))-1.8;
        p.x = abs(p.x);
        // Three overlapping ribs and a carved, two-toothed smile.
        float rib = length(p*float2(1.6,1.))-14.;
        float side = length((p-float2(9.,0.))*float2(1.22,1.))-13.;
        float skin = 1.-smoothstep(-.46,.46,min(rib,side));
        float eye = max(abs(p.x-7.)-.57*(8.-p.y),1.-p.y);
        float smile = max(abs(p.y+6.-.03*p.x*p.x)-2.2,p.x-11.5);
        smile = max(smile,min(1.4-abs(p.x-4.),p.y+6.));
        float cut = 1.-smoothstep(-.42,.42,min(eye,smile));
        float glow = flame*(1.-smoothstep(6.,25.,length(p)));
        float3 color = mix(float3(.51,.14,.025),float3(.97,.34,.048),dark);
        color *= .79+.21*smoothstep(-2.,1.,rib);
        color = mix(color,float3(1.,.65+.33*flame,.18),cut);
        float alpha = max(.14*glow,skin*(.39 + cut*.43*flame));
        float stalk = (1.-skin)*(1.-smoothstep(-.45,.45,stem));
        return float4(mix(color,float3(.31,.22,.16),stalk)*max(alpha,.48*stalk),max(alpha,.48*stalk));
    }

    float4 octoberGhost(float2 p, float t, float dark) {
        float fade = smoothstep(0.,.24,t)*(1.-smoothstep(.63,1.,t));
        if (fade <= 0.) return float4(0.);
        float sway = sin(10.*t + .22*p.y);
        p.x += sway*(.45 + .85*smoothstep(-1.,8.,p.y));
        float dome = length(float2(p.x,min(0.,p.y+2.)))-7.2;
        float hem = p.y-6.8-1.35*cos(p.x*1.15+15.*t);
        float body = 1.-smoothstep(-.5,.5,max(dome,hem));
        float eyes = length(float2(abs(p.x-.6)-2.55,(p.y+2.)*.67))-1.12;
        float mouth = length(float2(p.x-.75,(p.y-1.4)*.8))-.95;
        float face = 1.-smoothstep(-.43,.43,min(eyes,mouth));
        float3 tint = mix(float3(.26,.17,.42),float3(.86,.82,1.),dark);
        float alpha = fade*body*(.51-.16*smoothstep(0.,8.,p.y))*(1.-.96*face);
        return float4(tint*alpha,alpha);
    }

    fragment float4 halloweenPixel(October in [[stage_in]]) {
        if (in.kind == 0) return octoberWeb(in.p,in.motion,in.dark);
        if (in.kind == 1) return octoberHill(in.p,in.dark);
        if (in.kind >= 4) return octoberGhost(in.p,in.motion,in.dark);
        return octoberLantern(in.p,in.motion,in.dark);
    }
    """
}
