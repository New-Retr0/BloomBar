/// A small winter vignette in the sidebar, behind the falling snow.
enum WinterShader {
    static let source = """

    struct WinterArt {
        float4 position [[position]];
        float2 p;
        float3 light;
        float dark;
    };

    vertex WinterArt winterVertex(uint id [[vertex_id]], constant float4 &u [[buffer(0)]], constant float &width [[buffer(1)]]) {
        float scale = clamp((u.y-415.)/155., .58, 1.);
        float2 p = float2(id & 1, id >> 1)*float2(width/scale,106.);
        WinterArt out;
        out.position = float4(2.*(p*scale+float2(0.,68.))/max(u.xy,1.)-1.,0.,1.);
        out.p = p - float2(.5*(width/scale-148.),0.);
        out.light = .64 + .36*sin(float3(1.9,2.4,1.6)*u.z + float3(0.,2.,4.));
        out.dark = u.w;
        return out;
    }

    // Signed distances in points, blended in premultiplied alpha.
    void frostPaint(thread float4 &c, float d, float3 tint, float opacity = 1.) {
        float a = (1.-smoothstep(-.49,.49,d))*opacity;
        c = mix(c,float4(tint,1.),a);
    }

    float frostBox(float2 p, float2 halfSize, float radius) {
        float2 q = abs(p)-halfSize+radius;
        return length(max(q,0.))+min(max(q.x,q.y),0.)-radius;
    }

    float frostTwig(float2 p, float2 a, float2 b) {
        float2 v = b-a;
        return length(p-a-v*saturate(dot(p-a,v)/dot(v,v)));
    }

    void frostCane(thread float4 &c, float2 p) {
        if (abs(p.x)>14. || p.y>13. || p.y< -40.) return;
        float d = p.y>0. ? length(p)-8. : p.x-8.;
        if (p.x<0. && p.y<=0.) d = -length(float2(p.x+8.,min(p.y+3.,0.)));
        float along = p.y>0. ? 8.*atan2(p.y,p.x) : (p.x<0. ? 25.13-p.y : p.y);
        float stripe = abs(fract((along+.62*d)*.115)-.5);
        float3 sugar = mix(float3(.98,.14,.20),float3(1.,.985,.91),smoothstep(.16,.28,stripe));
        frostPaint(c,abs(d)-2.65,sugar*(1.-.27*smoothstep(.8,2.7,abs(d))));
    }

    void frostParcel(thread float4 &c, float2 p, float3 paper, float3 ribbon) {
        if (abs(p.x)>16. || abs(p.y)>20.) return;
        float3 shade = paper*(.78+.22*smoothstep(-13.,6.,p.x)-.19*smoothstep(4.,7.,p.y));
        frostPaint(c,frostBox(p,float2(13.,10.),1.7),shade);
        frostPaint(c,frostBox(p-float2(0.,8.),float2(14.3,3.),1.2),paper*1.12);
        frostPaint(c,frostBox(p-float2(0.,.5),float2(2.2,10.5),.45),ribbon);
        float2 q = float2(abs(p.x),p.y-11.);
        float2 bow = float2(q.x-4.,(q.y-.58*q.x)*1.6);
        frostPaint(c,abs(length(bow)-3.6)-1.05,ribbon);
        frostPaint(c,length(q)-2.35,ribbon*.88);
    }

    void frostBall(thread float4 &c, float2 p, float radius) {
        float light = saturate(.89+dot(p,float2(-.31,.44))/radius-.36*dot(p,p)/(radius*radius));
        frostPaint(c,length(p)-radius,mix(float3(.48,.68,.89),float3(.99,1.,1.),light));
    }

    void frostFriend(thread float4 &c, float2 p) {
        float3 ink = float3(.065,.105,.22);
        float3 berry = float3(.93,.115,.20);
        float3 honey = float3(1.,.78,.31);
        float2 arm = float2(abs(p.x),p.y);
        float twig = min(frostTwig(arm,float2(16.,36.),float2(32.,49.)),
                         frostTwig(arm,float2(26.,44.),float2(26.,51.)));
        frostPaint(c,twig-1.23,float3(.42,.24,.17));
        if (abs(p.x)>25.) return;
        frostBall(c,(p-float2(0.,33.))*float2(1.,1.06),23.);
        frostPaint(c,min(length(p-float2(4.,37.)),length(p-float2(5.,27.)))-2.05,ink);
        float2 face = p-float2(0.,62.);
        frostBall(c,face,16.8);
        face.x -= 2.5;
        float2 cheek = float2(abs(face.x),face.y);
        frostPaint(c,length(cheek-float2(9.,-2.))-2.5,float3(1.,.51,.49),.55);
        frostPaint(c,length(cheek-float2(5.4,2.))-1.72,ink);
        float smile = abs(length(face-float2(0.,.7))-8.1)-.69;
        frostPaint(c,max(smile,face.y+5.),ink);
        float carrot = max(abs(face.y+1.5+.075*face.x)-2.17+.20*face.x,-face.x);
        frostPaint(c,min(carrot,length(face-float2(0.,-1.5))-2.15),float3(1.,.42,.06));
        // Knit scarf with gold woven borders and a curled tail.
        float2 tail = float2(p.x+12.+.23*(37.-p.y),p.y-37.);
        float border = abs(abs(tail.y+6.7)-1.7);
        frostPaint(c,frostBox(tail,float2(4.,11.),1.4),mix(berry*.88,honey,1.-smoothstep(.3,.93,border)));
        float2 wrap = float2(p.x,p.y-46.-.009*p.x*p.x);
        frostPaint(c,frostBox(wrap,float2(16.,4.45),3.),berry*(.84+.16*smoothstep(-3.,2.,wrap.y)));
        float2 hat = float2(p.x-.16*(p.y-73.),p.y-73.+.16*p.x);
        float3 felt = ink + .14*smoothstep(-7.,-2.,hat.x)*(1.-smoothstep(-2.,9.,hat.x));
        frostPaint(c,frostBox(hat-float2(0.,10.),float2(12.,11.),2.),felt);
        frostPaint(c,frostBox(hat-float2(0.,4.),float2(12.,2.7),.6),berry);
        frostPaint(c,frostBox(hat,float2(19.,2.6),2.4),ink);
        frostPaint(c,frostBox(hat-float2(0.,20.5),float2(11.9,1.3),1.3),float3(.84,.93,1.));
        frostPaint(c,length((hat-float2(-11.,6.))*float2(.68,1.))-2.35,float3(.06,.56,.32));
        frostPaint(c,length(hat-float2(-8.,5.))-2.12,honey);
    }

    void frostSpark(thread float4 &c, float2 p, float light) {
        p = abs(p);
        float d = min(p.x,p.y)+.13*max(p.x,p.y);
        frostPaint(c,d-(.34+.57*light),float3(1.,.81,.39),light);
    }

    fragment float4 winterPixel(WinterArt in [[stage_in]]) {
        float2 p = in.p;
        float4 c = 0.;
        float rim = 16.+3.*sin(.085*p.x)+2.*sin(.13*p.x);
        float fade = smoothstep(0.,9.,p.y);
        float3 snow = mix(float3(.50,.72,.94),float3(.96,.99,1.),smoothstep(4.,rim,p.y));
        frostPaint(c,p.y-rim,snow,fade*.86);
        if (p.x<54.) {
            float2 q = p-float2(21.,50.);
            frostCane(c,float2(q.x+.24*q.y,q.y-.24*q.x));
        } else if (p.x>97.) {
            float2 q = p-float2(128.,52.);
            frostCane(c,float2(-q.x+.32*q.y,q.y+.32*q.x));
        }
        frostFriend(c,p-float2(70.,0.));
        float3 gold = float3(1.,.79,.28);
        float3 cream = float3(1.,.96,.82);
        frostParcel(c,(p-float2(32.,22.))/.89,float3(.08,.57,.52),gold);
        frostParcel(c,p-float2(108.,24.),float3(.87,.10,.20),gold);
        frostParcel(c,(p-float2(131.,17.))/.72,float3(.21,.44,.93),cream);
        frostPaint(c,p.y-9.-1.8*sin(.16*p.x),snow,.76*fade);
        frostSpark(c,p-float2(30.,77.),in.light.x);
        frostSpark(c,p-float2(110.,69.),in.light.y);
        frostSpark(c,p-float2(141.,39.),in.light.z);
        return c*mix(.89,.84,in.dark);
    }
    """
}
