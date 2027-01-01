#include <metal_stdlib>
using namespace metal;

// Procedural studio turntable for REDMI Buds 8 Pro. Model-space units: mm.
struct Scene {
    float4 frame, view, hinge;
    float4 left, right, lRot, rRot;
    float4 light;
};

vertex float4 screenTriangle(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    return float4(p * 2.0 - 1.0, 0, 1);
}

float2 rot(float2 p, float2 cs) { return p * cs.x + float2(-p.y,p.x) * cs.y; }
float2 back(float2 p, float2 cs) { return rot(p,float2(cs.x,-cs.y)); }
float3 model(float3 p, constant Scene &s) {
    p.yz = rot(p.yz, s.view.zw);
    p.xz = rot(p.xz, s.view.xy);
    return p;
}
float3 camera(float3 p, constant Scene &s) {
    p.xz = back(p.xz, s.view.xy);
    p.yz = back(p.yz, s.view.zw);
    return p;
}
float blendMin(float a, float b, float r) {
    float h = max(r-abs(a-b),0.f) / r;
    return min(a,b) - h*h*r*0.25;
}
float blendMax(float a, float b, float r) { return -blendMin(-a,-b,r); }
float2 closer(float2 a, float2 b) { return a.x < b.x ? a : b; }
float round2(float2 p) { return min(max(p.x,p.y),0.f) + length(max(p,0.f)); }
float roundedBox(float3 p) {
    return length(max(p,0.f)) + min(0.f, max(p.x,max(p.y,p.z)));
}
float egg(float3 p, float3 radii) {
    float3 q = p / radii;
    return (length(q) - 1.f) * min(radii.x, min(radii.y,radii.z));
}
float profile(float3 p, float height) {
    p.z += clamp(p.z,-13.f,13.f)*min(0.16f, 0.00014f*p.x*p.x + 0.00012f*p.y*p.y);
    float3 q = float3(abs(p.x)-15.2, -p.y-height+15.2, abs(p.z)*1.19-0.18);
    float side = (roundedBox(q) - 15.2) * 0.84;
    return blendMax(side,p.y,0.80);
}
float3 lidLocal(float3 p, constant Scene &s) {
    p.z += 11.95;
    p.yz = rot(p.yz,s.hinge.xy);
    p.z -= 11.95;
    p.y -= 0.29;
    return p;
}

// Bowl, raised charging tray, two tapered stem wells and a hinged, hollow lid.
float2 box(float3 p, constant Scene &s) {
    float3 q = p;
    q.x = abs(q.x);
    float3 cap = lidLocal(q,s);
    float d = profile(q,27.8);
    float dc = profile(cap*float3(1,-1,1),20.2);
    float m = 1;
    float mc = 1;
    if (q.y > -24 && q.y < 8) {
        float hollow = egg(q-float3(14.4,2.6,0.5),float3(12.7,9.4,10.65));
        float well = round2(float2(length(q.xz-float2(20.6,0.8))-3.22, -q.y-17.9)) - 1.0;
        float tray = blendMin(hollow,well,1.7);
        if (q.y > -0.72 && d < -q.y+0.9) {
            float3 t = q;
            t.z *= 1.19;
            float rim = length(float2(max(t.x-15.2,0.f),t.z));
            if (rim < 14.14) { m = 2; }
            d = max(d,0.085 - length(float2((rim-14.14)*0.68,t.y)));
        }
        if (-tray > d-0.1) m = 3;
        d = blendMax(d,-tray,0.65);
    }
    if (cap.y < 14 && cap.y > -5) {
        float bowl = egg(cap-float3(14.1,-0.15,0.5),float3(13.45,12.3,11.22));
        if (-bowl > dc-0.12) mc = 3;
        if (cap.y < 0.24 && dc < cap.y+0.7) mc = 2;
        dc = blendMax(dc,-bowl,0.70);
    }
    return closer(float2(d,m),float2(dc,mc));
}

constant float3 axis = float3(-0.80258,-0.26452,0.53472);
float3 budLocal(float3 p, bool right, constant Scene &s) {
    float4 base = right ? s.right : s.left;
    float4 r = right ? s.rRot : s.lRot;
    if (!right) p.x = -p.x;
    p -= base.xyz;
    p.xy = rot(p.xy,r.zw);
    p.xz = rot(p.xz,r.xy);
    return p;
}
float2 capsule(float3 p) {
    float3 stem = p - float3(5.05,-8.6,0.0);
    float bar = round2(float2(length(stem.xz)-1.36, abs(stem.y)-8.85))-2.08;
    float head = egg(p-float3(0.95,0,0),float3(9.7,8.64,8.37));
    float body = blendMin(head,bar,1.85);
    float along = dot(p,axis);
    float radial = length(p - axis*along);
    float tip = round2(float2(radial-4.10,abs(along-10.41)-1.5))-2.04;
    float bore = round2(float2(radial-2.06,11.6-along))-0.78;
    float silicone = blendMax(tip,-bore,0.36);
    float mat = bore < 0.4 && along > 10.2 ? 7 : 6;
    return closer(float2(body,bar < head ? 5 : 4),float2(silicone,mat));
}

float2 scene(float3 p, constant Scene &s) {
    float2 nearest = box(p,s);
    bool isRight = p.x > 0;
    float3 q = budLocal(p,isRight,s);
    // Both earphones remain on their side of the centre plane.
    float extent = max(length(q.xz)-14.9,abs(q.y+3.45)-16.25);
    if (extent < nearest.x) nearest = closer(nearest,capsule(q));
    return nearest;
}
float3 normalAt(float3 p, constant Scene &s) {
    float2 k = float2(0.028,-0.028);
    return normalize(k.xyy*scene(p+k.xyy,s).x + k.yyx*scene(p+k.yyx,s).x
                   + k.yxy*scene(p+k.yxy,s).x + k.xxx*scene(p+k.xxx,s).x);
}
float occ(float3 p, float3 n, constant Scene &s) {
    float blocked = 0;
    float scale = 0.70;
    for (int i=0;i<5;i++) {
        float d = 0.28 * float(1 << i);
        blocked += max(0.f,d-scene(p+n*d,s).x) * scale;
        scale *= 0.38;
    }
    return clamp(1.01 - blocked*0.83,0.3,1.f);
}
float mark(float x,float a,float width=0.065) {
    return 1.0-smoothstep(a-width,a+width,x);
}
float segment(float2 p, float2 start, float2 end) {
    float2 v=end-start;
    return length(p-start-v*saturate(dot(p-start,v)/dot(v,v)));
}
float decal(float2 p, bool right) {
    p.x = right ? p.x : -p.x;
    float d = segment(p, float2(-0.55,-0.82),float2(-0.55,0.82));
    if (right) {
        d = min(d,segment(p,float2(-0.55,0.82),float2(0.10,0.82)));
        d = min(d,segment(p,float2(-0.55,0.0),float2(0.10,0)));
        d = min(d,length(float2(min(0.f,p.x-0.10),abs(length(float2(max(p.x-0.10,0.f),p.y-0.41))-0.41))));
        d = min(d,segment(p,float2(0,0),float2(0.58,-0.82)));
    } else d=min(d,segment(p,float2(-0.55,-0.82),float2(0.55,-0.82)));
    return mark(d,0.109);
}

float3 finish(float3 p, float3 n, float mat, constant Scene &s) {
    float3 N = camera(n,s);
    float3 R = reflect(float3(0,0,-1),N);
    bool bud = mat >= 4;
    bool stem = mat == 5;
    bool rubber = mat >= 6;
    float gloss = stem ? 0.49 : (rubber ? 0.07 : (bud ? 0.29 : 0.17));
    float3 color = float3(0.735,0.817,0.852);
    if (mat==2) color = float3(0.70,0.78,0.82);
    if (mat==3) color = float3(0.60,0.694,0.75);
    if (mat==4) color = float3(0.635,0.727,0.777);
    if (stem) color = float3(0.58,0.686,0.745);
    if (rubber) color = float3(0.72,0.79,0.82);
    if (mat==7) color *= 0.47;
    float ao = occ(p,n,s);
    float key = saturate(dot(N,normalize(float3(-0.65,0.75,0.85))));
    float fill = saturate(dot(N,normalize(float3(0.9,0.32,0.4))));
    float rim = pow(1-saturate(N.z),3.f);
    float3 diffuse = color * (0.65 + key*0.36 + fill*0.19 + N.y*0.10);
    // Broad studio softboxes and two long strip lights reflected in the case.
    float3 spec = float3(1,0.99,0.97)*pow(saturate(dot(R,normalize(float3(-0.7,0.62,0.22)))),rubber?4.f:8.f);
    spec += float3(0.86,0.96,1)*pow(saturate(dot(R,normalize(float3(0.85,0.5,-0.38)))),8.f);
    float strip = exp(-30.f*(R.x+0.43)*(R.x+0.43))*smoothstep(-0.25f,0.38f,R.z);
    float rimBox = exp(-58.f*(R.x-0.83)*(R.x-0.83))*smoothstep(-0.1f,0.35f,R.z);
    float3 outColor = diffuse + gloss * (spec + 0.58*strip + 0.73*rimBox);
    outColor *= 1.0 - gloss * (0.2 + 0.37*exp(-17.f*(R.x-0.42)*(R.x-0.42)));
    outColor += rim * (0.33+gloss*0.5);
    outColor += pow(saturate(-N.y),5.f)*float3(0.22,0.255,0.28);
    if (mat == 1) {
        outColor += float3(0.119,0.127,0.136)*saturate(N.z)*smoothstep(-0.9,0.08,N.y);
    }
    if (bud) {
        // Light reaching the pods progressively increases as the lid opens.
        outColor *= 1.0 - 0.27*saturate(s.hinge.x)*smoothstep(-0.2,0.4,N.y);
        float3 q=budLocal(p,p.x>0,s);
        float along=dot(q,axis);
        if (mat==4) {
            outColor *= 1.0 - 0.26*mark(abs(along-5.15),0.049);
            if (q.x > 8.0) {
                float vent = length(float2(q.y-1.65,max(0.f,abs(q.z)-1.25)));
                outColor=mix(outColor,float3(0.09,0.125,0.17),mark(vent,0.51));
            }
        }
        if (mat==7) {
            float d = length(q-axis*along);
            outColor *= 0.53+0.37*smoothstep(1.4f,2.9f,d);
        }
        if (stem) {
            float hole = length(float2(q.z+0.32,max(abs(q.y+13.6)-0.85,0.f)));
            if (q.x > 7.2) outColor=mix(outColor,float3(0.12,0.16,0.19),mark(hole,0.35));
            if (q.z > 2.5 && q.y < -9) {
                outColor *= 1.0 - decal(q.xy-float2(5.05,-13.9),p.x>0)*0.34;
            }
            outColor *= 1.0-0.29*mark(abs(q.y+17.08),0.065);
            if (q.y < -18.6) {
                float pad = length(float2(abs(q.x-5.05)-1.25,q.z));
                outColor=mix(outColor,float3(0.82,0.69,0.45),mark(pad,0.70));
            }
        }
    } else if (mat==1 && p.z > 10.2 && p.y < 0.2) {
        float led = length(float2(max(0.f,abs(p.x)-5.45),p.y+4.95));
        float3 light=mix(float3(0.98,1.0,1.0),float3(0.22,0.94,0.51),s.light.y);
        outColor += light * (0.05+0.32*s.light.x) * exp(-led*led*0.38);
        outColor = mix(outColor,light,mark(led,0.32));
    }
    return saturate(outColor * (0.19 + 0.81*ao));
}

float4 renderPixel(float2 pixel, constant Scene &s) {
    float2 uv = (pixel-0.5*s.frame.xy)*s.frame.z/s.frame.y;
    uv.y = -uv.y;
    float3 origin = model(float3(uv,62.0),s) + float3(0,s.frame.w,0);
    float3 direction = model(float3(0,0,-1),s);
    float t=12;
    for (int step=0;step<88;step++) {
        float3 p=origin+direction*t;
        float2 hit=scene(p,s);
        if (hit.x < 0.026) {
            float3 n=normalAt(p,s);
            return float4(finish(p,n,hit.y,s),1);
        }
        t+=hit.x*0.835;
        if (t>121.f) break;
    }
    // Grounding shadow on the transparent plane, with a soft contact edge.
    float level= -27.8-s.frame.w;
    float2 uvShadow = (uv - float2(0,level*s.view.z-0.9)) / float2(19.0,2.85);
    float shade = 0.22*exp(-dot(uvShadow,uvShadow));
    return float4(float3(0.065,0.145,0.21)*shade,shade);
}
fragment float4 budsFragment(float4 pixel [[position]], constant Scene &s [[buffer(0)]]) {
    if (s.light.z < 1.5) return renderPixel(pixel.xy,s);
    if (s.light.z < 3) return 0.5 * (renderPixel(pixel.xy+float2(-0.24,0.21),s) +
                                     renderPixel(pixel.xy+float2(0.24,-0.21),s));
    return 0.25 * (renderPixel(pixel.xy+float2(-0.375,-0.125),s) +
                   renderPixel(pixel.xy+float2(0.125,-0.375),s) +
                   renderPixel(pixel.xy+float2(0.375,0.125),s) +
                   renderPixel(pixel.xy+float2(-0.125,0.375),s));
}
