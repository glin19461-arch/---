shader_type canvas_item;

varying vec2 pos;
void vertex(){
	pos = (MODEL_MATRIX * vec4(VERTEX,0.,1.)).xy;
}

void fragment(){
	vec3 rgb = COLOR.rgb;
	float plants = smoothstep(0.06,0.19,rgb.g-max(rgb.b,rgb.r));
	float shadow = sin(pos.x*.014 + sin(pos.y*.03))*.035+sin(pos.y*.024+pos.x*.011)*.045;
	float g = rgb.g;
	vec3 moss = mix(vec3(.11,.275,.255),vec3(.615,.685,.36),clamp(g-.08+shadow,0.,1.));
	rgb = mix(rgb,moss,plants*.93);
	vec2 xy = floor(pos/3.);
	float speckle = fract(sin(dot(mod(xy,vec2(372.,434.)),vec2(19.71,13.74))) * 2338.94);
	rgb += vec3(.04,.047,.021)*(speckle-.5);
	rgb += vec3(.022,.009,-.007);
	COLOR.rgb = rgb;
}
