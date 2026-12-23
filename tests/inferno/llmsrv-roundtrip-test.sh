#!/dis/sh.dis
load std

mount -ac {mntgen} /n >[2] /dev/null
bind -a '#I' /net >[2] /dev/null
ndb/cs
auth/factotum

factotumkey=`{os sh -c 'k=${ANTHROPIC_API_KEY:-}; if [ -n "$k" ]; then echo "key proto=pass service=anthropic user=apikey !password=$k"; fi'}
echo $factotumkey > /mnt/factotum/ctl >[2] /dev/null

llmsrv &
sleep 1

mkdir -p /tmp >[2] /dev/null

id=`{cat /mnt/llm/new}

# Install tool
echo '[{"name":"greet","description":"Say hello to someone. Args: name","input_schema":{"type":"object","properties":{"args":{"type":"string"}},"required":["args"]}}]' > /mnt/llm/$id/tools

# Step 1: Ask LLM to use tool
echo 'Use the greet tool to greet Alice. Just call the tool, nothing else.' > /mnt/llm/$id/ask
response=`{cat /mnt/llm/$id/ask}

# Check for STOP:tool_use
hasstop='no'
for w in $response {
	if {~ $w 'STOP:tool_use'} { hasstop='yes' }
}

if {~ $hasstop 'no'} {
	echo 'FAIL:step1:no STOP:tool_use in response'
	echo 'response:' $response
} {
	echo 'PASS:step1:got STOP:tool_use'
}

# Extract tool_use_id
toolline=''
for w in $response {
	if {~ $w 'TOOL:*'} { toolline=$w }
}

if {~ $toolline ''} {
	echo 'FAIL:step1:no TOOL: line'
} {
	echo 'PASS:step1:got TOOL line'
}

toolrest=`{echo $toolline | sed 's/^TOOL://'}
toolid=`{echo $toolrest | sed 's/:.*//'}

if {~ $toolid ''} {
	echo 'FAIL:step1:empty tool_use_id'
} {
	echo 'PASS:step1:parsed tool_use_id'
}

# Step 2: Submit tool result
echo 'TOOL_RESULTS
'^$toolid^'
Hello, Alice! Welcome!
---' > /mnt/llm/$id/ask
response2=`{cat /mnt/llm/$id/ask}

# Check step 2 response
haserr='no'
for w in $response2 {
	if {~ $w 'Error:*'} { haserr='yes' }
}

if {~ $haserr 'yes'} {
	echo 'FAIL:step2:got error'
	echo 'response:' $response2
} {
	echo 'PASS:step2:tool result accepted'
}

# Check for end_turn
hasend='no'
for w in $response2 {
	if {~ $w 'STOP:end_turn'} { hasend='yes' }
}

if {~ $hasend 'yes'} {
	echo 'PASS:step2:got STOP:end_turn'
} {
	# Could be another tool_use, which is also valid
	hastool='no'
	for w in $response2 {
		if {~ $w 'STOP:tool_use'} { hastool='yes' }
	}
	if {~ $hastool 'yes'} {
		echo 'PASS:step2:got STOP:tool_use (chained)'
	} {
		echo 'WARN:step2:no STOP line'
	}
}

# Verify debug dump ordering (step 2 request)
echo 'DUMP:' `{cat /tmp/llm-req-1.json}
