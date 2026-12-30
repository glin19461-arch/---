shader_type canvas_item;
render_mode unshaded;
uniform bool storm = false;
uniform bool indoor = false;
uniform bool still = false;
uniform bool title = false;
uniform vec4 dusk : source_color = vec4(0.12,0.25,0.26,0.14);

float rand(vec2 uv) {
	vec3 p = fract(uv.xyx * vec3(0.1031,0.1030,0.0973));
	p += dot(p,p.yzx+33.33);
	return fract((p.x+p.y)*p.z);
}
void fragment() {
	vec2 uv=SCREEN_UV;
	vec2 v=(uv-.5)*vec2(1.2,1.0);
	float edge=smoothstep(.16,.73,length(v));
	vec3 tint=dusk.rgb;
	float depth=dusk.a*(.18+edge*.82);
	if (title) {
		tint=vec3(.012,.075,.085);
		depth=.14*edge+.25*(1.-smoothstep(.03,.6,uv.x));
	}
	if (!still && !indoor) {
		vec2 pixel=floor(uv/SCREEN_PIXEL_SIZE*0.5);
		if (storm) {
			vec2 p=vec2(pixel.x+pixel.y*.18,pixel.y-TIME*210.);
			vec2 cell=vec2(19.,65.);
			vec2 f=fract(p/cell);
			float h=rand(floor(p/cell));
			float line=step(.3,h)*step(abs(f.x-h*.82),.018)*smoothstep(.0,.18,f.y)*(1.-smoothstep(.18,.24,f.y));
			tint+=vec3(.38,.50,.63)*line;
			depth+=line*.38;
		} else {
			vec2 p=pixel+vec2(-TIME*3.,TIME*5.);
			p.x+=3.*sin(p.y*.043+TIME);
			vec2 cell=vec2(63.,51.);
			vec2 f=fract(p/cell);
			vec2 q=floor(p/cell);
			float h=rand(q);
			float gleam=step(.78,h)*step(length(f-vec2(h,rand(q+3.))*.8-.05),.021)*(.52+.46*sin(TIME*1.4+94.*h));
			tint=mix(tint,vec3(1.,.85,.5),gleam);
			depth+=gleam*.65;
		}
	}
	COLOR=vec4(tint,clamp(depth,0.,1.));
}
